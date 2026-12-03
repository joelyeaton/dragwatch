# DragWatch

A macOS menu bar app that keeps windows movable when macOS stops dragging them.

DragWatch is a workaround for a bug in macOS 27 Golden Gate. It should stop being needed
once Apple fixes it.

## The bug

On macOS Golden Gate (seen on 27.2.1), window dragging can break partway through a login
session. When it does:

- Windows of apps that draw their own title bars will not move when you drag them. That
  covers Chrome and most Electron apps: Slack, VS Code, Claude, Discord and many others.
- Apps with standard title bars, such as System Settings and Finder, still drag normally.
- It stays broken until you log out or restart. Quitting the affected apps, relaunching the
  Dock or closing menu bar utilities does not help.

The cause is in how these apps move their windows. An app with a custom title bar cannot
rely on the system title bar, so on mouse-down it asks macOS to take over the drag
(`NSWindow.performDrag(with:)`). In the broken state macOS refuses every such request, from
every app, and the window never moves. While it is happening, Console shows this from the
affected apps:

```
Warning: Window move completed without beginning
```

What triggers it is not known. On the Mac where it was tracked down it appeared after about
a week without logging out. If you can reproduce it, the reports DragWatch writes (below)
are worth attaching to a Feedback Assistant report to Apple.

## What DragWatch does

- **Rescue drag.** Hold Control + Option and drag anywhere on a window to move it. This
  moves the window through the Accessibility API instead, which keeps working when the bug
  is active. The keys can be changed in Settings.
- **Drag check** (optional). About once an hour, when you pause, it runs a half-second test
  of the call that fails: a small square appears near the bottom-left corner of the screen
  and the pointer jumps to it and back. If dragging has broken, it notifies you and writes
  a report of what happened on the Mac since the last test that passed: app launches and
  quits, sleep and wake, screen lock, display changes and new event taps. That report is
  the best lead on what sets the bug off.
  If notifications are switched off for DragWatch it shows an alert window instead.

## Install

Download the disk image from the
[latest release](https://github.com/joelyeaton/dragwatch/releases/latest), open it and drag
DragWatch to Applications. The first time it runs it asks for Accessibility access, which
it needs in order to move windows.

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
