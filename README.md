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

and this from WindowServer, once for each drag it refuses:

```
[com.apple.SkyLight:packages] no client initiated window drag trait gesture to activate for mouse
```

To see whether your Mac is affected, try to drag a stuck window a few times and then run:

```bash
log show --last 10m --predicate 'process == "WindowServer" AND eventMessage CONTAINS "no client initiated window drag"'
```

A line for each attempt means it is this bug. A single stray line now and then also turns
up on a Mac where dragging works, so one on its own does not mean much.

### Known reports

Apple has this on file. If you report it too, mention the first number so yours is linked
to the same problem:

- **FB25207761**: the first public report, filed against the macOS 27.2 beta.
- **FB25841043**: filed for the Mac DragWatch was written on, running 27.2.1, with a
  sysdiagnose and the WindowServer log from when it broke.

The same symptom has been reported to the apps it shows up in:

- [anthropics/claude-code#102613](https://github.com/anthropics/claude-code/issues/102613)
- [warpdotdev/warp#16508](https://github.com/warpdotdev/warp/issues/16508)
- [microsoft/vscode#350518](https://github.com/microsoft/vscode/issues/350518)

None of those apps can fix it, since the refusal comes from macOS.

What triggers it is not known. On the Mac where it was tracked down, WindowServer had been
running for about a week when the first refusal was logged. Some people in the reports
above suspect it starts after a session that feeds the Mac input from somewhere else, such
as Universal Control, a remote desktop connection or iPhone Mirroring. That has not been
confirmed. If you can reproduce it, the reports DragWatch writes (below) are worth
attaching to a Feedback Assistant report to Apple. Read a report before you send it: it
lists the apps that were running.

## What DragWatch does

- **Rescue drag.** Hold Control + Option and drag anywhere on a window to move it. This
  moves the window through the Accessibility API instead, which keeps working when the bug
  is active. The keys can be changed in Settings. A click with the keys held that does not
  move is passed on to the app under the pointer, so shortcuts that use those keys with a
  click still work.
- **Drag check** (optional, off by default). About once an hour, when you pause, it tests
  the call that fails: a small square appears near the bottom-left corner of the screen and
  the pointer jumps to it and back, which takes under a second. If dragging has broken, it
  notifies you and writes a report of what happened on the Mac since the last test that
  passed: app launches and quits, sleep and wake, screen lock, display changes and new
  event taps. That report is the best lead on what sets the bug off.
  If notifications are switched off for DragWatch it shows an alert window instead.
  The test only clicks once it has confirmed its own square is the frontmost thing at that
  spot. If a menu, another window or the lock screen is in the way, it skips the test.
  It also waits while an app is keeping the display awake, which is what video players,
  calls and presentations do, for up to four hours.

## Privacy

- DragWatch watches the modifier keys and, while you hold the rescue keys, the mouse. It
  does not read what you type, and nothing it sees is stored.
- To write its reports, DragWatch keeps a log of app launches and quits, sleep and wake,
  screen lock and display changes while Drag check is on. With Drag check off it records
  none of them. Log lines are removed after two weeks.
- A report also lists every app that was running when dragging broke. Reports are kept
  until you delete them. Read one through before you attach it to anything.
- The log and the reports stay on your Mac, in `~/Library/Logs/DragWatch`. DragWatch sends
  nothing anywhere: no analytics, no account. Its only network request is the check for
  updates, which fetches a file from GitHub.

## Install

Download the disk image from the
[latest release](https://github.com/joelyeaton/dragwatch/releases/latest), open it and drag
DragWatch to Applications. The first time it runs it asks for Accessibility access, which
it needs in order to move windows.

DragWatch updates itself through [Sparkle](https://sparkle-project.org).

## Requirements

macOS 13 or later, and Accessibility permission. It has only been run on macOS 27.2.1 on
Apple silicon, which is where the bug is. The Intel build passes its self-tests under
Rosetta on that Mac; it has not been run on an Intel Mac or on older systems.

## Building

```bash
./build.sh
```

Produces `build/DragWatch.app`, universal, signed with your Developer ID certificate if one
is in the keychain (ad-hoc otherwise). The first build downloads Sparkle into `Vendor/` and
checks it against a pinned checksum. Bundle identifier, version and build number are set
at the top of `build.sh` and can be overridden from the environment.

Four self-tests can be run from a terminal that has Accessibility permission. Each borrows
the pointer for a second or two. Quit any other running copy of DragWatch first: two
copies both act on the same click.

```bash
build/DragWatch.app/Contents/MacOS/DragWatch --selftest            # the watchdog check
build/DragWatch.app/Contents/MacOS/DragWatch --selftest-rescue     # the rescue drag
build/DragWatch.app/Contents/MacOS/DragWatch --selftest-click      # a click with the keys held passes through
build/DragWatch.app/Contents/MacOS/DragWatch --selftest-recovery   # the rescue drag after its taps are killed
```

## Releasing

```bash
NOTARY_PROFILE=<profile> VERSION=1.0.3 BUILD=4 ./release.sh
```

Builds, notarises and staples the app, packages it as a signed, notarised disk image
(`build/DragWatch-<version>.dmg`), and rewrites `appcast.xml`, the feed installed copies
check for updates. Every release needs a higher `BUILD` than the last.

Both the disk image and the feed are signed with a Sparkle update key kept in the releasing
Mac's keychain (`Vendor/Sparkle-*/bin/generate_keys` creates or shows it). Its public half
is in `build.sh`. Installed copies only accept an update signed with that key, and from
1.0.2 they also ignore a feed that is not signed with it, so someone who got control of
this repository could not change what the update window says. Keep a backup of the key.
`appcast.xml` must not be edited by hand: any change needs it signed again.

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
