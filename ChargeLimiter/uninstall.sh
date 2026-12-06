#!/bin/bash
# Removes ChargeLimiter from this Mac: stops the privileged helper daemon and deletes it, its
# LaunchDaemon plist, the app and the installer receipts. Must run as root.
#
# Used in two places, so they can't drift apart:
#   - the app's "Uninstall ChargeLimiter…" menu item (run with administrator privileges)
#   - the postinstall script of ChargeLimiter-<version>-Uninstall.pkg (build.sh)
#
# The app passes its own location in CHARGELIMITER_APP (positional arguments are not used:
# Installer passes the package path as $1 to a postinstall script).

LABEL="com.lars.ChargeLimiter.PrivilegedHelper"
APP="${CHARGELIMITER_APP:-/Applications/ChargeLimiter.app}"

if [[ $EUID -ne 0 ]]; then
    echo "uninstall.sh must run as root" >&2
    exit 1
fi

if launchctl print "system/$LABEL" >/dev/null 2>&1; then
    launchctl bootout "system/$LABEL" || true
fi
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL"

# Only ever delete an app bundle named ChargeLimiter.app.
if [[ "$APP" == */ChargeLimiter.app && -d "$APP" ]]; then
    rm -rf "$APP"
fi

for pkg in com.lars.ChargeLimiter.pkg.app com.lars.ChargeLimiter.pkg.helper; do
    pkgutil --forget "$pkg" >/dev/null 2>&1 || true
done

exit 0
