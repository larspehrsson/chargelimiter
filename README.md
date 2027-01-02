# ChargeLimiter

A macOS menu bar app that stops your MacBook's battery charging at a level you choose, to reduce battery wear when the Mac is plugged in most of the time.

## Features

- **Charge limit:** pick a target from 50% to 95%. Charging stops when the battery reaches it, and resumes when it drops 2% below.
- **Top Up to 100%:** charge fully once, for example before a trip. The limit comes back on by itself afterwards (on macOS 27, once you unplug the Mac).
- **Keep Alive:** two modes, either indefinitely or for a preset duration (15 minutes to 8 hours):
  - **Prevent Sleep:** keeps the Mac, Wi-Fi, SSH and background agents running while still letting the display turn off and lock.
  - **Keep Screen On:** keeps the display on and prevents idle sleep.
- **Prevent Lid Sleep:** an independent toggle (`pmset -a disablesleep 1` through the helper) that keeps the Mac awake even with the lid closed and can be combined with **Keep Screen On**. Leave it on, or choose a duration (15 minutes to 8 hours) under **Prevent Lid Sleep For**; this timer is separate from Keep Alive's. Shows a red lightning icon in the menu bar to warn that power is consumed continuously (including when `disablesleep` was already enabled on startup), and restores the previous `disablesleep` setting when ChargeLimiter quits.
- **Menu bar status:** the icon shows whether the limit is on. Under **Menu Bar Icon**, show or hide the battery icon and the percentage, pick a horizontal or vertical battery, choose which Keep Alive icon is added while Keep Alive is enabled, and choose what right-clicking the icon does (open the menu, toggle Prevent Sleep, toggle Keep Screen On, or toggle Prevent Lid Sleep).
- **Energy Mode:** switch between Automatic, Low Power and High Power, separately for battery and adapter power, as in **System Settings › Battery**. Only the modes your Mac supports are shown.
- **Notifications:** optional macOS notifications (with sound) when your charge limit is reached, when Top Up reaches 100%, and when a Keep Alive or Prevent Lid Sleep timer ends. Configure them under **Notifications**.
- **Launch at Login:** start ChargeLimiter when you log in, so the limit is always applied. It's a login item, listed under System Settings › General › Login Items.
- **Automatic updates:** checks daily for a new version and offers to install it, or check now with **About ChargeLimiter › Check for Updates…**. Installing an update asks for an administrator password, because it also updates the helper.

## Scripts and AI agents

Anything that can run a shell command, such as an AI agent working on a long task, can turn **Prevent Lid Sleep** on and off by opening a URL. It doesn't need an administrator password, and it starts ChargeLimiter if it isn't running.

```shell
open -g "chargelimiter://prevent-lid-sleep?state=on"              # on for 2 hours
open -g "chargelimiter://prevent-lid-sleep?state=on&minutes=30"   # on for 30 minutes (1 to 1440)
open -g "chargelimiter://prevent-lid-sleep?state=off"
pmset -g | grep SleepDisabled                                     # check after a few seconds: 1 is on, 0 is off
```

- Turning it on this way always has a time limit, and shows a notification. Opening the URL again restarts the time limit.
- If you've already turned it on in the menu, `state=on` never makes it end sooner: without a time limit it stays on, and a duration you chose can only be extended.
- `state=off` turns it off however it was turned on.
- A URL with a mistake in it is ignored.

For Claude Code, there are ready-made hooks that turn it on while Claude is working and off when it finishes: see [Keep the Mac awake while Claude Code works](docs/claude-code/README.md).

## Requirements

- An Apple Silicon Mac (arm64)
- macOS 26 or later

## How it works

macOS lets only root write to the System Management Controller (SMC), which controls charging. ChargeLimiter therefore has two parts:

| Part | What it does |
| --- | --- |
| `ChargeLimiter.app` (`ChargeLimiter/`) | Menu bar UI. Watches the battery level and decides when charging should be on or off. |
| Privileged helper (`PrivilegedHelper/`) | A small LaunchDaemon (`com.lars.ChargeLimiter.PrivilegedHelper`) running as root. The app asks it over XPC to enable or disable charging, and it writes the SMC key (`CHTE`, or `BCLM`/`BCDS` on older firmware). |

### macOS 27 and later

The macOS 27 firmware no longer has those SMC keys. Instead, ChargeLimiter sets macOS's own charge limit (the one in **System Settings › Battery › Charging**) to your target, through the helper. As a result, on macOS 27:

- macOS enforces the limit, so it stays in place after you quit ChargeLimiter and across restarts. Turning the limit off in ChargeLimiter removes it.
- While plugged in above the limit, the Mac runs on its battery until it's down to the limit, instead of just holding the level. The menu shows the limit macOS reports.
- Uninstalling from the menu removes the limit. The uninstall pkg doesn't; set **System Settings › Battery › Charging** back to 100% yourself if you use it.

## Install

### Homebrew

```shell
brew install --cask larspehrsson/tap/chargelimiter
```

Homebrew may ask you to trust the tap first. It also asks for an administrator password, to install the helper. ChargeLimiter then updates itself, so `brew upgrade` skips it unless you add `--greedy`.

### Installer

Download `ChargeLimiter-<version>.pkg` from [Releases](../../releases) and open it. It installs the app into `/Applications` and the helper into `/Library/PrivilegedHelperTools`, then starts the helper. The installer is signed and notarized.

### Uninstall

If you installed it with Homebrew, run the command below. On macOS 27 and later, turn the limit off in ChargeLimiter first, or macOS keeps it.

```shell
brew uninstall --cask chargelimiter         # add --zap to remove its settings too
```

Otherwise, choose **About ChargeLimiter › Uninstall ChargeLimiter…** in the menu. It switches charging back on, then removes the helper, its LaunchDaemon and the app (macOS asks for an administrator password), along with the login item and the app's settings.

If you've already deleted the app, the helper is still installed: open `ChargeLimiter-<version>-Uninstall.pkg` from the [latest release](https://github.com/larspehrsson/chargelimiter/releases/tag/latest) to remove it.

## Development

Building, signing, releases, updates and debugging are described in [DEVELOPMENT.md](DEVELOPMENT.md).

## License

[MIT](LICENSE)
