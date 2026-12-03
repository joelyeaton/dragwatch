# DragWatch

A macOS menu bar app that keeps windows movable when macOS stops dragging them.

## The problem

Apps that draw their own title bars (Chrome, Slack and most Electron apps) start a window
drag by asking macOS to do it. Occasionally macOS starts refusing that request for the whole
login session. Those windows can no longer be dragged by their title bars, while apps with
standard title bars carry on working. Logging out resets it.

## What DragWatch does

- **Rescue drag.** Hold Control + Option and drag anywhere on a window to move it. This goes
  through the Accessibility API, which keeps working when title-bar dragging is broken.
- **Watchdog** (optional). About once an hour, when you pause, it runs a half-second check
  of the failing call. If dragging has broken it notifies you and writes a report of what
  happened on the Mac since the last check that passed: app launches and quits, sleep and
  wake, screen lock, display changes and new event taps.
  If notifications are switched off for DragWatch it shows an alert window instead.

Reports are saved in `~/Library/Logs/DragWatch`.

DragWatch updates itself through [Sparkle](https://sparkle-project.org).

## Requirements

macOS 13 or later, and Accessibility permission.

## Building

```bash
./build.sh
```

Produces `build/DragWatch.app`, universal, signed with your Developer ID certificate if one
is in the keychain (ad-hoc otherwise). The first build downloads Sparkle into `Vendor/` and
checks it against a pinned checksum. Bundle identifier, version and build number are set
at the top of `build.sh` and can be overridden from the environment.

Two self-tests can be run from a terminal that has Accessibility permission. Each borrows
the pointer for under a second:

```bash
build/DragWatch.app/Contents/MacOS/DragWatch --selftest          # the watchdog check
build/DragWatch.app/Contents/MacOS/DragWatch --selftest-rescue   # the rescue drag
```

## Releasing

```bash
NOTARY_PROFILE=<profile> VERSION=1.0.0 BUILD=1 ./release.sh
```

Builds, notarises and staples the app, packages it as a signed, notarised disk image
(`build/DragWatch-<version>.dmg`), and rewrites `appcast.xml`, the feed installed copies
check for updates. Every release needs a higher `BUILD` than the last.

The feed is signed with a Sparkle update key kept in the releasing Mac's keychain
(`Vendor/Sparkle-*/bin/generate_keys` creates or shows it). Its public half is in `build.sh`.
Keep a backup of that key: installed copies only accept updates signed with it.

To publish, attach the disk image to a GitHub release, then commit and push `appcast.xml`.
The exact commands are at the top of `release.sh`.

## Layout

- `Sources/RescueDrag.swift` — the modifier-drag window mover
- `Sources/Watchdog.swift` — the periodic drag check
- `Sources/Journal.swift` — the event journal and incident reports
- `Sources/WelcomeWindow.swift` — first-run welcome sheet (SwiftUI)
- `Sources/SettingsWindow.swift` — the Settings window (SwiftUI)
- `Sources/AppState.swift` — the state the two windows draw from
- `Sources/Notifier.swift` — system notifications
- `Sources/Updater.swift` — software updates (Sparkle)
- `Sources/main.swift` — menu bar item and app lifecycle
- `tools/make-icon.swift` — draws the app icon
- `appcast.xml` — the update feed

## Licence

MIT. See `LICENSE`.
