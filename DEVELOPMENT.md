# ChargeLimiter: developer notes

How to build, sign, release and debug ChargeLimiter. For what the app does, see the [README](README.md).

## Building

Needs Xcode 26.

```text
Usage: build.sh [command]

Commands:
  build      Build and sign the app and helper (default)
  package    Build, sign and create signed installer + uninstaller pkgs in dist/
  install    Build, sign, then install the LaunchDaemon, helper and app on this Mac (sudo)
  uninstall  Remove the LaunchDaemon and helper from this Mac (sudo)
  clean      Remove build/ and dist/
```

Run `./build.sh -h` to list the environment variables (signing identities, version, notarization).

- An unsigned local build: `SKIP_CODESIGN=1 ./build.sh`
- Build and install on this Mac: `./build.sh install`
- Remove everything ChargeLimiter has installed on this Mac, plus build output: `./clean.sh`

### Signing and notarization

By default the app is signed with `Developer ID Application: LARS PEHRSSON (XX2RQ3WPAH)` and the pkgs with `Developer ID Installer: LARS PEHRSSON (XX2RQ3WPAH)`. Use `CODESIGN_IDENTITY` and `INSTALLER_IDENTITY` to choose other identities. `INSTALLER_IDENTITY=""` builds unsigned pkgs.

To notarize a local build, store a notarytool profile once (`xcrun notarytool store-credentials <profile>`) and run:

```shell
NOTARIZE=1 NOTARY_PROFILE=<profile> ./build.sh package
```

The app is notarized and stapled before it is packaged. If the pkgs are signed, they are then notarized and stapled too.

### Releases (GitHub Actions)

`.github/workflows/build.yml` builds, signs and notarizes the installer on every push:

- **Push to `main`:** the pkgs replace those on the [`latest`](https://github.com/larspehrsson/chargelimiter/releases/tag/latest) release (version `1.2.<run number>`).
- **Push a tag `vX.Y.Z`:** creates a release `ChargeLimiter X.Y.Z` with the pkgs, then updates the [Homebrew cask](#homebrew) to it.
- **Pull requests:** build only. The pkgs are kept as a workflow artifact.

It uses these repository secrets:

| Secret | Contents |
| --- | --- |
| `APPLE_CERTIFICATE` | Developer ID Application certificate, base64-encoded .p12 |
| `APPLE_CERTIFICATE_PASSWORD` | Password of that .p12 |
| `APPLE_SIGNING_IDENTITY` | e.g. `Developer ID Application: LARS PEHRSSON (XX2RQ3WPAH)` |
| `APPLE_API_KEY` | App Store Connect API key ID |
| `APPLE_API_ISSUER` | App Store Connect issuer ID (a UUID) |
| `APPLE_API_PRIVATE_KEY` | Contents of the API key's .p8 file |
| `APPLE_INSTALLER_CERTIFICATE` | *Optional.* Developer ID Installer certificate, base64-encoded .p12 |
| `APPLE_INSTALLER_CERTIFICATE_PASSWORD` | *Optional.* Password of that .p12 |
| `APPLE_INSTALLER_IDENTITY` | *Optional.* e.g. `Developer ID Installer: LARS PEHRSSON (XX2RQ3WPAH)` |
| `SPARKLE_PRIVATE_KEY` | Private EdDSA key the update pkg is signed with (see [Updates](#updates)) |
| `TAP_DEPLOY_KEY` | Private SSH key that can write to the Homebrew tap (see [Homebrew](#homebrew)) |

Without the installer secrets, the pkgs are unsigned, but the app inside them is still notarized. Without any Apple secrets, the app is signed ad-hoc and not notarized.

### Homebrew

The cask is `Casks/chargelimiter.rb` in [homebrew-tap](https://github.com/larspehrsson/homebrew-tap). It installs the tagged releases, because the pkgs on `latest` are replaced by every build. To release a new version to Homebrew:

1. Push `main`. If the major or minor version changes, set `BASE_VERSION` in `build.yml` first, so later builds from `main` aren't numbered below the release.
2. Push the tag: `git tag vX.Y.Z && git push origin vX.Y.Z`. Push it after `main`, so its build number is the higher one and Sparkle doesn't offer the `main` build as an update to it.

`update-tap.yml` then sets the cask's `version` and `sha256`. It ignores tags that aren't plain versions (such as `v1.2.0-beta`) and never goes back to an older version. To run it again for a release: `gh workflow run update-tap.yml -f tag=vX.Y.Z`.

It pushes with a deploy key that can write to the tap only. To replace the key, delete the old one in the tap's **Settings › Deploy keys**, then:

```shell
ssh-keygen -t ed25519 -N "" -C "chargelimiter CI" -f tap-key
gh repo deploy-key add tap-key.pub -R larspehrsson/homebrew-tap --allow-write --title "chargelimiter CI"
gh secret set TAP_DEPLOY_KEY -R larspehrsson/chargelimiter < tap-key
rm tap-key tap-key.pub
```

### Updates

The app updates itself with [Sparkle](https://sparkle-project.org). Each build from `main` signs its installer pkg with the Sparkle EdDSA key and publishes `appcast.xml` on the `latest` release. The app reads it from `SUFeedURL` in `Support/ChargeLimiter-Info.plist`, checks daily (or with **About ChargeLimiter › Check for Updates…**), and offers the update. An update is the installer pkg, so the app and the helper are updated together, and macOS asks for an administrator password to install it.

Sparkle compares `CFBundleVersion`, which CI sets to the run number, so every new build from `main` is newer. Tagged `v*` releases are not in the feed. The feed and the pkgs must be downloadable without signing in, so the repository has to be public.

The private key is the `SPARKLE_PRIVATE_KEY` secret and is also in the login keychain of the Mac that made it (account `chargelimiter`). Its public half is `SUPublicEDKey` in `Support/ChargeLimiter-Info.plist`; if the key is ever replaced, installed copies reject updates until they are reinstalled by hand. Export the key with:

```shell
.spm/artifacts/sparkle/Sparkle/bin/generate_keys --account chargelimiter -x sparkle-private-key.txt
```

## Debugging

Follow the helper's log:

```shell
log stream --predicate 'subsystem == "com.lars.ChargeLimiter.PrivilegedHelper"' --level debug
```

Check the daemon:

```shell
sudo launchctl print system/com.lars.ChargeLimiter.PrivilegedHelper
```

To reset the app's settings, quit it and run `defaults delete au.pehrsson.ChargeLimiter`.

### macOS 27 native limit

On macOS 27 the SMC charge keys are gone, and the app uses macOS's own Charge Limit (`NativeChargeLimit.swift`), following the open-source [chargelimit](https://github.com/chargelimit/chargelimit) app:

- **Setting it** (the helper, as root): writes `MCLFeatureState = 1` and `mclLimitValue = N` to `/var/root/Library/Preferences/com.apple.smartcharging.topoffprotection`, then posts `com.apple.smartcharging.defaultschanged` with `notifyutil`. Tested on macOS 27.2 with 70%, which is outside the 30–65% and 80–95% values System Settings offers.
- **Removing it** (the app, in the user's session): the private PowerUI framework's `PowerUISmartChargeClient` `disableMCL:`.
- **Reading it back:** `pmset -g battlimit`, on adapter power only (on battery macOS reports no limit, even though it keeps one). Entries with `chargeSocLimitReason = manualChargeLimit` are the limit; `optimizedBatteryCharging` entries are ignored.

Both mechanisms are undocumented and may change in a later macOS release.
