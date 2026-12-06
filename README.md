# ChargeLimiter

A macOS menu bar app that stops your MacBook's battery charging at a level you choose, to reduce battery wear when the Mac is plugged in most of the time.

## Features

- **Charge limit:** pick a target from 50% to 95%. Charging stops when the battery reaches it, and resumes when it drops 2% below.
- **Top Up to 100%:** charge fully once, for example before a trip. The limit comes back on by itself afterwards.
- **Menu bar status:** the icon shows whether the limit is on.

## Requirements

- An Apple Silicon Mac (arm64)
- macOS 26 or later

## How it works

macOS lets only root write to the System Management Controller (SMC), which controls charging. ChargeLimiter therefore has two parts:

| Part | What it does |
| --- | --- |
| `ChargeLimiter.app` (`ChargeLimiter/`) | Menu bar UI. Watches the battery level and decides when charging should be on or off. |
| Privileged helper (`PrivilegedHelper/`) | A small LaunchDaemon (`com.lars.ChargeLimiter.PrivilegedHelper`) running as root. The app asks it over XPC to enable or disable charging, and it writes the SMC key (`CHTE`, or `BCLM`/`BCDS` on older firmware). |

## Install

Download `ChargeLimiter-<version>.pkg` from [Releases](../../releases) and open it. It installs the app into `/Applications` and the helper into `/Library/PrivilegedHelperTools`, then starts the helper.

If macOS says the installer can't be opened because it isn't signed, go to **System Settings → Privacy & Security** and click **Open Anyway**. (Builds made without a Developer ID Installer certificate have an unsigned pkg. The app inside is still notarized.)

### Uninstall

Open `ChargeLimiter-<version>-Uninstall.pkg` from the same release. It stops the helper and removes the helper, its LaunchDaemon and the app.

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

- **Push to `main`:** the pkgs replace those on the [`latest`](../../releases/tag/latest) release (version `1.0.<run number>`).
- **Push a tag `vX.Y.Z`:** creates a release `ChargeLimiter X.Y.Z` with the pkgs.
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

Without the installer secrets, the pkgs are unsigned, but the app inside them is still notarized. Without any Apple secrets, the app is signed ad-hoc and not notarized.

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
