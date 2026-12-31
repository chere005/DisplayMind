# DisplayMind guide

The long version of the [README](../README.md): everything it used to say.

Easily switch between different display configurations. More well tested on Mac than Windows.

[DisplayMind for Windows](../Windows/README.md) is a native C++/Win32 companion with display presets, monitor recognition across docks, connection rules, sound selection, Miracast control, and independent recovery. Windows builds and releases use the tools in `Windows/tools` and `windows-vX.Y.0` tags.

<img src="../assets/logo-preview.png" width="128" alt="DisplayMind silver DM logo">

![DisplayMind](displaymind.png)

- Capture the current arrangement, then edit rotation, resolution, refresh rate, main display, extended positions, and mirroring.
- Switch presets from the window or menu bar.
- Filter presets by included monitors, organize them into collapsible folders, and see each saved arrangement in its thumbnail.
- Recognize the same physical monitor after a dock assigns it a different display UUID.
- Connect a saved AirPlay receiver before applying a preset, including from connection rules.
- Apply a default when selected displays or USB docks/devices are connected or absent.
- Arrange rule priority; require an exact display set or allow extra displays.
- An applied preset stays; for 10 seconds a countdown offers Revert. A separate process rolls back an apply that never finishes.
- Optionally launch at login (**Open at login** in the ⋯ menu, beside **Open data folder**). DisplayMind has a normal Dock icon and a menu-bar item; closing the window leaves it running, and clicking the Dock icon reopens the window.

## Use

Open DisplayMind and choose **Capture current layout** in the sidebar. Give the preset a name, adjust it, and save it. **Apply preset** applies it and offers **Revert** for 10 seconds; do nothing and it stays; **Edit preset…** reopens the editor, where a click on a display selects it and a drag moves it. The sidebar and the menu-bar menu mark the preset whose layout the displays have now. Double-click a preset in the sidebar, or choose **Rename** from its ⋯ menu, to rename it in place; renaming never affects its rules. Rename reveals a preset inside a collapsed folder. Return saves a valid name, Escape cancels, and an invalid name or failed write keeps the draft visible with feedback. Capturing an unchanged current layout also marks it ready for automatic rules.

Connection rules switch presets by themselves when displays or docks come and go. Choose **Connection rules…** in the ⋯ menu beside **Edit preset…**; **Done** goes back. In a rule, choose a preset and mark each relevant display or USB device **Connected** or **Absent**. All conditions must match. The first eligible rule wins after connections settle for three seconds. DisplayMind does not poll: display, USB and wake notifications trigger a check (bursts are coalesced), a timer runs only during a revert countdown, recovery wait or settle window, and a 60-second fallback re-check covers a missed notification. Rules also run on launch and wake. A manually selected preset remains active until the next connection change, wake, or rule change. Automatic switching is off until you turn it on: once there is a rule, its switch is on the rules page, in the ⋯ menu and in the menu bar.

[Layout editor](preset-editor.png) · [Connection rules](connection-rules.png) · [Rule editor](rule-editor.png)

An edited preset must be applied and kept once before it can run automatically. Every application is verified against the preset and retried up to three times while macOS settles (a mirror can drop after a rotation); automatic applications revert on failure. Newly connected USB devices appear automatically. Previously selected devices remain available in the rule editor after disconnecting.

Use **Includes displays** above the preset list to check several monitors without reopening the filter. **All selected** finds layouts containing every checked monitor; **Any selected** finds layouts containing at least one. The result count updates as you choose, and **Clear** shows all presets again. Saved monitors remain in the filter when disconnected. The folder-plus button creates a folder. A preset's **Move to folder** menu assigns it, and a folder's chevron collapses or expands its contents. Folder names and collapsed states are saved, and collapsing a folder keeps the current preset selected. Arrow keys move between visible preset rows when the list has keyboard focus. Removing a folder keeps its presets under **Ungrouped** and keeps their connection rules. Each preset's thumbnail shows its saved arrangement, with the main screen highlighted and mirrors stacked behind their source.

## AirPlay

A preset that contains an AirPlay display connects its receiver when it is applied, and a preset without that display stops the stream: the preset says which displays there are. Capture a layout while the receiver is connected through macOS Screen Mirroring and the preset is linked to it by itself; presets captured before 0.7.0 are linked the next time that display is connected. The editor's **AirPlay** section shows the receiver and its display, and **Connect a receiver when applying** turns the link off for a preset you would rather connect by hand.

[AirPlay preset editor](airplay-editor.png)

**Allow AirPlay control** opens the macOS Accessibility permission settings. Enable DisplayMind there so it can use the Screen Mirroring controls. The permission is needed only to start or stop a stream. Receiver pairing codes and macOS approval prompts remain under your control.

Applying a preset stops any AirPlay stream it has no display for, connects its own receiver and waits up to 30 seconds for that display, then applies the arrangement and offers Revert. Reverting puts the streams back as they were: one the change started is stopped, one it stopped is reconnected, including if the app exits.

Connection rules can trigger while the preset’s AirPlay display is offline. Use a dock or another display as the connection condition; an explicit condition requiring the AirPlay display to be connected still means it must already be connected. An AirPlay connection made by DisplayMind does not immediately trigger another rule.

DisplayMind recognises an AirPlay display from what macOS reports about it, and finds the receiver in Control Center's Screen Mirroring list by a saved control identifier or by name; it never falls back to an arbitrary receiver. On macOS 26 a connected receiver is stopped with its **Stop Mirroring**/**Stop Extending** button; earlier systems toggle its checkbox. If macOS moves those controls, `DisplayMind --airplay-probe report.txt --open` (launched with `open -n -g DisplayMind.app --args …` so the app's own permission applies) writes what Control Center exposes. This feature controls screen streaming, not audio-only AirPlay or Sidecar.

## Sound

A preset saves the Mac's default sound output and input when captured; the editor's **Sound** section changes either, or leaves one on **Don't change**. Devices are matched by CoreAudio UID. Bluetooth headphones in use are never taken off: a side whose current device is Bluetooth is left alone when a preset is applied, and when that device disconnects the active preset's device takes over instead of whatever macOS falls back to. A device you choose yourself while the headphones stay connected is left alone. Applying the preset sets them after the displays verify (output also becomes the alert-sound device). A saved device that is not connected is skipped and named in the status or notification; the layout stays. A sound error is reported without reverting the layout. Reverting or recovering an unfinished apply puts back the previous devices after the layout, best effort. A verified change stays when its Revert window expires. Changing only the sound devices keeps a preset eligible for automatic rules.

## Install

On the [Releases](https://github.com/chere005/DisplayMind/releases) page, choose `DisplayMind-<version>.dmg` for Apple silicon or `DisplayMind-<version>-intel.dmg` for Intel. Both require macOS 13 or later. Open the disk image and drag DisplayMind to Applications. Apple notarizes both the signed app and disk image for each Mac processor.

DisplayMind checks GitHub quietly on launch and daily while running. When a newer release is available, the DisplayMind menu offers **Install DisplayMind x.y.z…** and macOS can notify you once per version; **Check for Updates…** in the app menu or the menu bar checks on demand. **Install and Relaunch** downloads the release's disk image, compares it with the published SHA-256 checksum, and copies DisplayMind out of it only if the app is signed with DisplayMind's Developer ID (team 2LGYTL3FSJ), has the same bundle identifier and a newer version, is notarized by Apple and includes a matching app and display helper for your processor. It then swaps the new copy in place, puts the old one back if the new one fails its self-check, and reopens DisplayMind. The update waits while a display change is pending or a recovery is running. When GitHub rate-limits the check, DisplayMind waits until the time GitHub gives before asking again. If DisplayMind cannot write to its folder, or runs from a disk image, **Download in Browser** opens the disk image instead.

## Build

Requires macOS 13 or later and Xcode with Swift 5.9 or later. The build produces separate Apple silicon and Intel apps. No downloaded packages, Homebrew, or network access are needed for building after cloning.

```sh
tools/preflight.sh
tools/install.sh
open /Applications/DisplayMind.app
```

The native app is `dist/DisplayMind.app`. The other build is in `dist/x86_64/` or `dist/arm64/`. Signing: `DISPLAYMIND_SIGNING_IDENTITY` if set (`-` forces ad hoc); otherwise the login keychain's only `Developer ID Application` identity, with hardened runtime and a secure timestamp; otherwise ad hoc. A stable identity keeps the Accessibility grant across rebuilds (an ad-hoc signature changes each build). The build prints the architectures and which kind of signature was used.

`tools/install.sh [dir]` installs into `/Applications` or `dir`, updating an existing copy in place. It refuses while a display change is pending, closes the running installed app (and relaunches it), leaves previews and watchdog processes alone, and keeps the previous bundle until the new one passes `--diagnostics`, restoring it otherwise.

`tools/dmg.sh` signs, notarizes and staples both disk images and the apps inside them. It checks Gatekeeper’s verdict and verifies the processor type of each app and its helper. `--publish` attaches both images and SHA-256 checksums to the release. `--unnotarized` builds local images for inspection. Notarization uses the App Store Connect key named by `ASC_KEY_ID` and `ASC_ISSUER_ID` when both are set (it also works while the screen is locked). Otherwise it needs a notarytool keychain profile named `DisplayMind` (or `DISPLAYMIND_NOTARY_PROFILE` / `APPLE_KEYCHAIN_PROFILE`).

Run `tools/tdtp.sh` for a release with full preflight or `tools/dtp.sh` for a release with build, diagnostics and watchdog checks from a clean `main`. The lane bumps the minor version and build number (or reuses an untagged bump), builds both notarized images, commits, tags `vX.Y.0`, pushes atomically, publishes the images with a GitHub release, records the tag in MindSuite and installs the native build. Without either login it stops before tagging. `--dry-run` prints the mutating commands.

## Storage and privacy

Settings and rollback journals live in `~/Library/Application Support/DisplayMind`; a `~/DisplayMind` folder from 0.4 and earlier is moved there on first launch. The app has no analytics or account. Display UUIDs and hardware identities, preset folders and their collapsed state, USB identities, AirPlay receiver selections, and sound device names and UIDs stay in local settings. macOS handles the network connection and screen streaming when AirPlay is selected. **Open data folder** reveals local settings. Invalid or newer settings files are preserved and reported instead of silently reset. Existing presets without an AirPlay or sound setting retain their behavior.

While a preset is being applied, and for the revert window after it, `pending-change.json` holds the previous configuration. A separate watchdog restores it if you revert, or if the apply never finishes because the app hangs or exits mid-change. Once the new layout has verified it stays, even if the app exits before the window closes. A failed rollback retains a `restoring-*.json` snapshot and records the failure. Reopening the app resumes recovery for an interrupted pending change. It also finishes a restore the watchdog claimed but never completed (a `restoring-*.json` with no result, under an hour old), and reports a failed recovery that happened while the app was closed, once.

Automatic switches post a notification ("Automatically applied …"). With the window closed, errors post a notification and stay in the menu-bar menu as a line with **Dismiss error**; with the window open they appear as an alert. Allow notifications for DisplayMind in System Settings if macOS prompts.

## Compatibility

Display control uses a bundled build of [displayplacer 1.4.0](https://github.com/jakehilborn/displayplacer/tree/v1.4.0), under its MIT license. Rotation relies on Apple's private MonitorPanel framework. Available modes, rotation, and mirroring depend on macOS and the display/driver; rejected settings trigger recovery. The editor shows modes reported for the current orientation and transposes dimensions when rotated. macOS can reject a particular rotated mode.

Mirrored displays share their source's rotation, resolution, and position. A preset that keeps a mirror leaves it connected while it is applied, so an AirPlay mirror does not drop because another display rotates. macOS names only the screens it draws to, so a mirror takes its product name from the display itself; a preset captured earlier with a placeholder such as “External display 2” picks up the real name the next time that display is connected. AirPlay presets can initiate their saved receiver connection; other displays must already be connected. Display UUIDs can change with some docks, adapters, or macOS updates. DisplayMind saves a monitor’s reported vendor, model and serial number and updates preset, mirror and connection-rule references when that identity uniquely identifies a reconnected monitor. Older presets learn this identity while their saved UUID is connected. Missing serial numbers or ambiguous identities are left unchanged rather than matched by name. A monitor that reports a different model number (a Wacom One 12 reports two) is still recognised when its vendor, serial number and name all agree and no other saved or connected display could be it; the saved model number then follows the display. USB devices without serial numbers are identified by vendor, product, and port, so moving one to another port requires updating its rule. Display disabling is not offered in the editor; an already disabled display is preserved when captured.

## Development

`DisplayMindCore` contains configuration validation, displayplacer parsing, rule matching, connection settling, and JSON storage. `DisplayMind` contains SwiftUI, the USB registry reader, process execution, and rollback watchdog. Vendor provenance and modifications are recorded in `Vendor/displayplacer/ORIGIN.md`.

Preflight builds the app, runs the full fixture-based suite, verifies the bundle and version, and performs read-only diagnostics against connected hardware. Tests never change live display settings. To render the interface offscreen with synthetic data:

```sh
dist/DisplayMind.app/Contents/MacOS/DisplayMind --render-preview /tmp/displaymind.png
```

Add `--dark`, `--rules`, `--editor`, `--rule-editor`, `--airplay`, and state flags such as `--pending`, `--empty`, `--unavailable`, `--long` or `--many` (listed at the top of `Sources/DisplayMind/Preview.swift`); `--settings copy.json` renders a copy of real presets, and `--show` opens the same synthetic window on screen. The preview store uses a display helper that only fails, so nothing it does can reach the real displays, and automated tests use fake connection controls and never start or stop a real AirPlay stream.

The silver DM mark uses MindSuite's charcoal tile, rounded 9-unit strokes and 96-unit grid, with the short M that NoteMind and PlanMind share. `tools/generate-icon.swift` shares one path across `assets/logo.svg`, `assets/logo-square.svg`, the PNGs, menu-bar PDF, and app iconset.

## Licensing

DisplayMind is distributed under the [MIT License](../LICENSE). Open `LICENSE.txt` beside the app in the disk image to read it before copying DisplayMind. The macOS app includes its license and the bundled displayplacer's [MIT License](../Vendor/displayplacer/LICENSE) and [provenance](../Vendor/displayplacer/ORIGIN.md) in `DisplayMind.app/Contents/Resources`. Windows setup shows the license and notices before you install or update. The Windows portable ZIP and installation include both files.
