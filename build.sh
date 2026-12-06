#!/usr/bin/env bash
# Builds, signs, packages and (optionally) notarizes ChargeLimiter and its privileged helper.
# Run with -h for usage.

set -euo pipefail

# --- Configuration ---
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_PATH="$ROOT_DIR/ChargeLimiter.xcodeproj"
APP_TARGET="ChargeLimiter"
HELPER_TARGET="PrivilegedHelper"

BUILD_DIR="$ROOT_DIR/build"
PACKAGES_DIR="$ROOT_DIR/.spm" # Swift packages (Sparkle); kept outside build/ so clean builds reuse them
OUT_DIR="$ROOT_DIR/dist"
PRODUCTS_DIR="$BUILD_DIR/Build/Products/Release"
APP_PATH="$PRODUCTS_DIR/ChargeLimiter.app"
APP_EXECUTABLE="$APP_PATH/Contents/MacOS/ChargeLimiter"

SERVICE_LABEL="com.lars.ChargeLimiter.PrivilegedHelper"
HELPER_NAME="$SERVICE_LABEL" # the helper target's PRODUCT_NAME
HELPER_BUILT_PATH="$PRODUCTS_DIR/$HELPER_NAME"
APP_BUNDLE_HELPER_DIR="$APP_PATH/Contents/Library/LaunchServices"
APP_BUNDLE_HELPER="$APP_BUNDLE_HELPER_DIR/$HELPER_NAME"

PLIST_SRC="$ROOT_DIR/ChargeLimiter/$SERVICE_LABEL.plist"
HELPER_DST="/Library/PrivilegedHelperTools/$HELPER_NAME"
PLIST_DST="/Library/LaunchDaemons/$SERVICE_LABEL.plist"

PKG_ID_APP="com.lars.ChargeLimiter.pkg.app"
PKG_ID_HELPER="com.lars.ChargeLimiter.pkg.helper"
PKG_ID_UNINSTALL="com.lars.ChargeLimiter.pkg.uninstall"

# Signing (override with environment variables)
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-Developer ID Application: LARS PEHRSSON (XX2RQ3WPAH)}"
INSTALLER_IDENTITY="${INSTALLER_IDENTITY-Developer ID Installer: LARS PEHRSSON (XX2RQ3WPAH)}"
SKIP_CODESIGN="${SKIP_CODESIGN:-}"

# Versioning (empty = use the values in the Xcode project)
VERSION="${VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
UNIVERSAL="${UNIVERSAL:-0}"

# Notarization
NOTARIZE="${NOTARIZE:-0}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEY_PATH="${NOTARY_KEY_PATH:-}"
NOTARY_KEY_ID="${NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${NOTARY_ISSUER:-}"

# --- Logging ---
info() { echo -e "\033[1;34m➡︎ $*\033[0m"; }
success() { echo -e "\033[1;32m✅ $*\033[0m"; }
warn() { echo -e "\033[1;33m⚠︎ $*\033[0m" >&2; }
error() { echo -e "\033[1;31m❌ $*\033[0m" >&2; }

usage() {
	cat <<EOF
Usage: $(basename "$0") [command]

Commands:
  build      Build and sign the app and helper (default)
  package    Build, sign and create signed installer + uninstaller pkgs in dist/
  install    Build, sign, then install the LaunchDaemon, helper and app on this Mac (sudo)
  uninstall  Remove the LaunchDaemon and helper from this Mac (sudo)
  clean      Remove build/ and dist/

Environment variables:
  CODESIGN_IDENTITY="..."   Developer ID Application identity ("-" for ad-hoc)
                              default: $CODESIGN_IDENTITY
  INSTALLER_IDENTITY="..."  Developer ID Installer identity used to sign the pkgs
                              (INSTALLER_IDENTITY="" for unsigned pkgs). default: $INSTALLER_IDENTITY
  SKIP_CODESIGN=1           Don't sign the app or the pkgs
  VERSION=X.Y.Z             Set the marketing version (CFBundleShortVersionString)
  BUILD_NUMBER=N            Set the build number (CFBundleVersion)
  UNIVERSAL=1               Build arm64 + x86_64 (default: arm64 only)
  NOTARIZE=1                Notarize and staple the app, and the pkgs if they're signed
                              ('package' only). Needs either
                              NOTARY_PROFILE=<notarytool keychain profile>, or
                              NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER (App Store Connect API key)
EOF
}

require() {
	command -v "$1" >/dev/null 2>&1 || {
		error "Required tool '$1' not found. Install the Xcode command line tools."
		exit 1
	}
}

# --- Build ---
clean_build() {
	info "Cleaning build/ and dist/"
	rm -rf "$BUILD_DIR" "$OUT_DIR"
}

ensure_arch_slices() {
	local binary="$1" arch
	[[ -f "$binary" ]] || { error "Missing binary: $binary"; exit 1; }
	for arch in $ARCHS; do
		lipo -info "$binary" 2>/dev/null | grep -qw "$arch" || {
			error "Missing $arch slice in $binary"
			exit 1
		}
	done
}

sign_code() {
	local args=(--force --options runtime --sign "$CODESIGN_IDENTITY")
	# A secure timestamp needs a real identity; ad-hoc ("-") signing can't have one.
	[[ "$CODESIGN_IDENTITY" != "-" ]] && args+=(--timestamp)
	codesign "${args[@]}" "$@"
}

do_build() {
	require xcodebuild
	rm -rf "$BUILD_DIR"

	ARCHS="arm64"
	[[ "$UNIVERSAL" == "1" ]] && ARCHS="arm64 x86_64"
	info "Building for: $ARCHS"

	# Signing is done below with codesign, so Xcode doesn't need a team or profile.
	local args=(
		-project "$PROJECT_PATH"
		-configuration Release
		-sdk macosx
		-clonedSourcePackagesDirPath "$PACKAGES_DIR"
		-derivedDataPath "$BUILD_DIR"
		ARCHS="$ARCHS"
		ONLY_ACTIVE_ARCH=NO
		CODE_SIGN_IDENTITY=""
		CODE_SIGNING_ALLOWED=NO
	)
	[[ -n "$VERSION" ]] && args+=(MARKETING_VERSION="$VERSION")
	[[ -n "$BUILD_NUMBER" ]] && args+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")

	# The helper first: the app's "Embed Helper" phase copies it into the bundle.
	info "Building the privileged helper"
	xcodebuild build -scheme "$HELPER_TARGET" "${args[@]}"
	info "Building the app"
	xcodebuild build -scheme "$APP_TARGET" "${args[@]}"

	mkdir -p "$APP_BUNDLE_HELPER_DIR"
	cp "$HELPER_BUILT_PATH" "$APP_BUNDLE_HELPER"

	[[ -d "$APP_PATH/Contents/Frameworks/Sparkle.framework" ]] || {
		error "Sparkle.framework is missing from the app bundle"
		exit 1
	}
	ensure_arch_slices "$APP_EXECUTABLE"
	ensure_arch_slices "$APP_BUNDLE_HELPER"

	if [[ -n "$SKIP_CODESIGN" ]]; then
		warn "SKIP_CODESIGN set; the app is not signed"
	else
		info "Signing with: $CODESIGN_IDENTITY"
		# Inside-out: the helper and Sparkle first, then the app around them.
		sign_code --identifier "$SERVICE_LABEL" "$APP_BUNDLE_HELPER"
		local sparkle="$APP_PATH/Contents/Frameworks/Sparkle.framework"
		if [[ -d "$sparkle" ]]; then
			# The order Sparkle's docs prescribe (--deep would drop the Downloader's entitlements).
			sign_code "$sparkle/Versions/B/XPCServices/Installer.xpc"
			sign_code --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
			sign_code "$sparkle/Versions/B/Autoupdate"
			sign_code "$sparkle/Versions/B/Updater.app"
			sign_code "$sparkle"
		fi
		sign_code "$APP_PATH"

		info "Verifying signatures"
		codesign --verify --deep --strict --verbose=2 "$APP_PATH"
		# Fails until notarized (the pkg carries the ticket), so it's informational only.
		spctl --assess --type execute --verbose "$APP_PATH" || true
	fi

	success "Built $APP_PATH"
}

# --- Notarization ---
notarize_file() {
	# Submits a .pkg/.zip/.dmg to Apple's notary service and fails unless it's accepted.
	local file="$1"
	local auth_args=()
	if [[ -n "$NOTARY_PROFILE" ]]; then
		auth_args=(--keychain-profile "$NOTARY_PROFILE")
	elif [[ -n "$NOTARY_KEY_PATH" && -n "$NOTARY_KEY_ID" && -n "$NOTARY_ISSUER" ]]; then
		auth_args=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
	else
		error "NOTARIZE=1 needs NOTARY_PROFILE, or NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER"
		return 1
	fi

	info "Submitting $(basename "$file") for notarization (this can take a few minutes)"
	local out status id
	out=$(xcrun notarytool submit "$file" "${auth_args[@]}" --wait --output-format json) || true
	echo "$out"
	status=$(/usr/bin/plutil -extract status raw -o - - <<<"$out" 2>/dev/null) || status=""
	id=$(/usr/bin/plutil -extract id raw -o - - <<<"$out" 2>/dev/null) || id=""
	if [[ "$status" != "Accepted" ]]; then
		error "Notarization of $(basename "$file") failed (status: ${status:-unknown})"
		[[ -n "$id" ]] && xcrun notarytool log "$id" "${auth_args[@]}" || true
		return 1
	fi
	success "Notarized: $(basename "$file")"
}

can_notarize() {
	[[ "$NOTARIZE" == "1" && -z "$SKIP_CODESIGN" && "$CODESIGN_IDENTITY" != "-" ]]
}

notarize_app() {
	# Notarize and staple the app itself, so it passes Gatekeeper even from an unsigned pkg.
	can_notarize || return 0
	require xcrun
	local zip="$BUILD_DIR/ChargeLimiter-notarize.zip"
	rm -f "$zip"
	ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$zip"
	notarize_file "$zip"
	rm -f "$zip"
	info "Stapling ticket to ChargeLimiter.app"
	xcrun stapler staple "$APP_PATH"
}

# --- Install / uninstall on this Mac ---
do_install() {
	info "Installing privileged helper and LaunchDaemon (requires sudo)"

	[[ -x "$APP_BUNDLE_HELPER" ]] || { error "Helper not found at $APP_BUNDLE_HELPER"; exit 1; }
	[[ -f "$PLIST_SRC" ]] || { error "Plist not found at $PLIST_SRC"; exit 1; }

	if launchctl print system/"$SERVICE_LABEL" >/dev/null 2>&1; then
		info "Stopping existing service"
		sudo launchctl bootout system/"$SERVICE_LABEL" || true
	fi

	info "Installing LaunchDaemon plist"
	sudo cp "$PLIST_SRC" "$PLIST_DST"
	sudo chown root:wheel "$PLIST_DST"
	sudo chmod 644 "$PLIST_DST"

	info "Installing helper executable"
	sudo mkdir -p "/Library/PrivilegedHelperTools"
	sudo cp "$APP_BUNDLE_HELPER" "$HELPER_DST"
	sudo chown root:wheel "$HELPER_DST"
	sudo chmod 755 "$HELPER_DST"

	codesign --verify --verbose=2 "$HELPER_DST" ||
		warn "Code signature verification failed for helper. launchd may refuse to start it."

	info "Bootstrapping LaunchDaemon"
	if ! sudo launchctl bootstrap system "$PLIST_DST"; then
		error "launchctl bootstrap failed for $PLIST_DST"
		echo "   Inspect: sudo launchctl print-disabled system | grep $SERVICE_LABEL"
		echo "   And:     log show --predicate 'subsystem == \"com.apple.xpc.launchd\"' --last 5m | grep -i chargelimiter"
		exit 1
	fi

	info "Enabling service"
	sudo launchctl enable system/"$SERVICE_LABEL" || { error "launchctl enable failed for $SERVICE_LABEL"; exit 1; }

	info "Kickstarting service"
	sudo launchctl kickstart -k system/"$SERVICE_LABEL" || { error "launchctl kickstart failed for $SERVICE_LABEL"; exit 1; }

	if ! sudo launchctl print system/"$SERVICE_LABEL" >/dev/null 2>&1; then
		error "Service $SERVICE_LABEL is not registered after bootstrap."
		echo "   Likely causes: bad plist, code-signing rejection, or SIP restriction."
		exit 1
	fi
	success "Daemon registered"
	sudo launchctl print system/"$SERVICE_LABEL" | sed -n '1,40p' || true

	info "Installing application to /Applications"
	sudo rm -rf "/Applications/ChargeLimiter.app"
	sudo ditto "$APP_PATH" "/Applications/ChargeLimiter.app"
	sudo chown -R "$(id -un):$(id -gn)" "/Applications/ChargeLimiter.app"

	success "Install complete. Watch logs with:"
	echo "   log stream --predicate 'subsystem == \"$SERVICE_LABEL\"' --level info"
}

do_uninstall() {
	info "Removing privileged helper and LaunchDaemon (requires sudo)"
	if launchctl print system/"$SERVICE_LABEL" >/dev/null 2>&1; then
		sudo launchctl bootout system/"$SERVICE_LABEL" || true
	fi
	sudo rm -f "$PLIST_DST" "$HELPER_DST"
	success "Uninstall complete"
}

# --- Packaging ---
pkg_sign_args() {
	if [[ -z "$SKIP_CODESIGN" && -n "$INSTALLER_IDENTITY" ]]; then
		printf '%s\n' --sign "$INSTALLER_IDENTITY"
	fi
}

check_installer_identity() {
	[[ -n "$SKIP_CODESIGN" || -z "$INSTALLER_IDENTITY" ]] && return 0
	if ! security find-identity -v -p basic | grep -qF "$INSTALLER_IDENTITY"; then
		error "Installer identity not found in the keychain: $INSTALLER_IDENTITY"
		echo "   Create a 'Developer ID Installer' certificate at developer.apple.com,"
		echo "   or set INSTALLER_IDENTITY (\"\" builds unsigned pkgs)."
		exit 1
	fi
}

do_package() {
	require pkgbuild
	require productbuild
	[[ -d "$APP_PATH" ]] || { error "App not found at $APP_PATH; run '$0 build' first"; exit 1; }
	[[ -f "$APP_BUNDLE_HELPER" ]] || { error "Helper not found at $APP_BUNDLE_HELPER"; exit 1; }
	[[ -f "$PLIST_SRC" ]] || { error "LaunchDaemon plist not found at $PLIST_SRC"; exit 1; }

	local sign=() line
	while IFS= read -r line; do sign+=("$line"); done < <(pkg_sign_args)
	[[ ${#sign[@]} -eq 0 ]] && warn "No installer identity; the pkgs are unsigned"

	local app_version build_version
	app_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo 1.0)
	build_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "$app_version")

	local work="$BUILD_DIR/pkg"
	local components="$work/components"
	local helper_root="$work/helper_root"
	local app_root="$work/app_root"
	local scripts="$work/scripts"
	local uninstall_scripts="$work/uninstall_scripts"
	local final_pkg="$OUT_DIR/ChargeLimiter-$app_version.pkg"
	local uninstall_pkg="$OUT_DIR/ChargeLimiter-$app_version-Uninstall.pkg"
	local plist_name host_archs
	plist_name=$(basename "$PLIST_SRC")
	host_archs="arm64"
	[[ "$UNIVERSAL" == "1" ]] && host_archs="arm64,x86_64"

	notarize_app

	rm -rf "$work"
	mkdir -p "$components" "$scripts" "$uninstall_scripts" "$OUT_DIR"

	info "Staging helper payload"
	mkdir -p "$helper_root/Library/PrivilegedHelperTools" "$helper_root/Library/LaunchDaemons"
	cp "$APP_BUNDLE_HELPER" "$helper_root/Library/PrivilegedHelperTools/$HELPER_NAME"
	cp "$PLIST_SRC" "$helper_root/Library/LaunchDaemons/$plist_name"
	chmod 755 "$helper_root/Library/PrivilegedHelperTools/$HELPER_NAME"
	chmod 644 "$helper_root/Library/LaunchDaemons/$plist_name"

	cat >"$scripts/postinstall" <<EOF
#!/bin/bash
# Post-install: (re)start the ChargeLimiter helper daemon.
if launchctl print system/"$SERVICE_LABEL" >/dev/null 2>&1; then
    launchctl bootout system/"$SERVICE_LABEL" || true
fi
launchctl bootstrap system "$PLIST_DST"
launchctl enable system/"$SERVICE_LABEL"
launchctl kickstart -k system/"$SERVICE_LABEL"
exit 0
EOF
	chmod +x "$scripts/postinstall"

	info "Building helper component package"
	pkgbuild --root "$helper_root" --identifier "$PKG_ID_HELPER" --version "$build_version" \
		--install-location / --ownership recommended --scripts "$scripts" \
		${sign[@]+"${sign[@]}"} "$components/ChargeLimiterHelper.pkg"

	info "Building app component package"
	mkdir -p "$app_root/Applications"
	ditto "$APP_PATH" "$app_root/Applications/ChargeLimiter.app"
	cat >"$work/app_component.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>BundleHasStrictIdentifier</key>
		<true/>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleIsVersionChecked</key>
		<true/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
		<key>RootRelativeBundlePath</key>
		<string>Applications/ChargeLimiter.app</string>
	</dict>
</array>
</plist>
EOF
	pkgbuild --root "$app_root" --identifier "$PKG_ID_APP" --version "$app_version" \
		--install-location / --ownership recommended --component-plist "$work/app_component.plist" \
		${sign[@]+"${sign[@]}"} "$components/ChargeLimiterApp.pkg"

	cat >"$work/Distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="1">
  <title>ChargeLimiter</title>
  <options customize="never" require-scripts="false" hostArchitectures="$host_archs"/>
  <choices-outline>
    <line choice="choice.app"/>
    <line choice="choice.helper"/>
  </choices-outline>
  <choice id="choice.app" title="ChargeLimiter Application" description="Installs the menu bar app" start_selected="true" enabled="false">
    <pkg-ref id="$PKG_ID_APP"/>
  </choice>
  <choice id="choice.helper" title="Privileged Helper" description="Installs the privileged helper daemon" start_selected="true" enabled="false">
    <pkg-ref id="$PKG_ID_HELPER"/>
  </choice>
  <pkg-ref id="$PKG_ID_APP" version="$app_version" auth="Root">ChargeLimiterApp.pkg</pkg-ref>
  <pkg-ref id="$PKG_ID_HELPER" version="$build_version" auth="Root">ChargeLimiterHelper.pkg</pkg-ref>
</installer-gui-script>
EOF

	info "Assembling product archive"
	productbuild --distribution "$work/Distribution.xml" --package-path "$components" \
		${sign[@]+"${sign[@]}"} "$final_pkg"

	info "Building uninstall package"
	cat >"$uninstall_scripts/postinstall" <<EOF
#!/bin/bash
# Script-only package that removes the ChargeLimiter helper, LaunchDaemon and app.
if launchctl print system/"$SERVICE_LABEL" >/dev/null 2>&1; then
    launchctl bootout system/"$SERVICE_LABEL" || true
fi
rm -f "$PLIST_DST" "$HELPER_DST"
rm -rf "/Applications/ChargeLimiter.app"
pkgutil --forget "$PKG_ID_APP" >/dev/null 2>&1 || true
pkgutil --forget "$PKG_ID_HELPER" >/dev/null 2>&1 || true
exit 0
EOF
	chmod +x "$uninstall_scripts/postinstall"
	pkgbuild --nopayload --identifier "$PKG_ID_UNINSTALL" --version "$build_version" \
		--scripts "$uninstall_scripts" ${sign[@]+"${sign[@]}"} "$uninstall_pkg"

	rm -rf "$work"

	if can_notarize; then
		if [[ ${#sign[@]} -eq 0 ]] || ! can_notarize; then
			warn "Unsigned pkgs; only the app inside them is notarized"
		else
			local f
			for f in "$final_pkg" "$uninstall_pkg"; do
				notarize_file "$f"
				xcrun stapler staple "$f"
			done
		fi
	fi

	success "Installer:   $final_pkg"
	success "Uninstaller: $uninstall_pkg"
}

# --- Main ---
cmd="${1:-build}"
case "$cmd" in
build) do_build ;;
package) check_installer_identity && do_build && do_package ;;
install) do_build && do_install ;;
uninstall) do_uninstall ;;
clean) clean_build ;;
-h | --help | help) usage ;;
*)
	error "Unknown command: $cmd"
	usage
	exit 1
	;;
esac
