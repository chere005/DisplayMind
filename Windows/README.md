# DisplayMind for Windows

Easily switch between different display configurations. A native C++20/Win32 implementation of DisplayMind's display presets and connection-based layouts (version 3.0.0, the same number as macOS). The Mac source remains alongside it as the behavioral reference. Windows has its own OS adapters and settings; it does not run the Mac code.

## Install

Run **DisplayMind-Setup-3.0.0-x64.exe**. It installs for your account only (no administrator rights) into `%LOCALAPPDATA%\Programs\DisplayMind`, adds a Start menu shortcut (in a UtilityMind folder; an older top-level shortcut is removed) and a Settings > Apps entry (with Uninstall), and can open DisplayMind when it finishes. Installing over an older version (including 0.3.0) replaces the program in place and never touches `%LOCALAPPDATA%\DisplayMind` (presets, rules, settings, recovery files) or the **Open at login** registration. A running DisplayMind is closed and reopened. Setup stops without changing anything while a display change is waiting for Keep/Revert or recovery is running, and puts the previous files back if any step fails.

Switches: `/S` silent, `/LAUNCH` open the app afterwards, `/UNINSTALL` (used by `Uninstall.exe`) with `/DELETEDATA` to also delete presets and settings (kept by default). Exit codes: 0 done, 1 failed, 2 blocked by an active apply or recovery, 3 DisplayMind would not quit. Silent runs log to `%TEMP%\DisplayMind-Setup.log`. The portable ZIP (`DisplayMind-Windows-3.0.0-x64.zip`) is still published: extract it and open **DisplayMind.exe**; a portable copy does not self-update. Every download has a `.sha256` next to it. `LICENSE` and `THIRD-PARTY-NOTICES.txt` ship in both.

## Run

Open **DisplayMind.exe**. The x64 executable uses Windows system libraries and includes the C++ runtime; it needs no Electron, browser engine, .NET runtime or administrator installation. Windows 10 and Windows 11 are the intended platforms. This development build is unsigned.

Choose **Capture current layout**, name the preset, and save. In **Edit preset**, select a display in the diagram or the native display picker. Drag an extended display to move it, enter exact coordinates, use **Place beside**, or **Make main**. Choose its rotation, driver-reported resolution/refresh rate, or mirror source. Mirrored displays follow their source. Displays captured as disabled stay disabled; the editor does not offer disabling all screens.

Releasing a dragged display snaps it to the nearest available edge. The editor explains overlapping or separated arrangements before saving, because Windows would otherwise move them. Unsaved preset names, sound selections, positions, and rule conditions survive a dock change while their monitor paths follow the reconnected hardware.

**Apply preset** verifies the result, retries up to three times, then offers **Keep** and **Revert** for ten seconds. Verified layouts stay when the countdown ends. Closing the window leaves the tray app running. The tray menu lists presets under their folder names (a bold lavender heading per folder, separators between groups; **Ungrouped** appears only when folders exist), pauses automatic switching once there is a connection rule, shows errors, offers **Check for updates** and quits. Right-click a folder and toggle **Show in tray menu** to hide it from the tray menu; the choice is saved in `settings.json` and the sidebar marks hidden folders **Not in tray**. (macOS calls this "Show in menu bar".) Opening DisplayMind again restores its existing window.

Choose **Includes displays** to filter by one or more monitors. Select **All selected** or **Any selected** to change how those checks combine. Each preset shows a thumbnail of its saved arrangement. Use **New folder** and the preset menu's **Move to folder** to organize your layouts. Click a folder to collapse it, or right-click it to rename or remove it. Removing a folder moves its presets to **Ungrouped**. Double-click a preset or press F2 to rename it in place.

## Connection rules

Connection rules switch presets by themselves when displays or docks come and go. They are off until you use them: choose **Connection rules…** in the ••• menu, add a rule, then turn on **Automatic switching** there or in the ••• menu.

Rules are ordered. Mark each relevant display or USB device **Connected**, **Absent** or **Ignore**. Every marked condition must match. The first eligible rule wins after connections settle for three seconds. **Only when no other display is connected** requires the preset's exact display set; turn it off to permit extra screens, which remain usable.

An unchanged capture is immediately eligible. An edited layout must be applied and kept once before automation can use it. A verified automatic apply keeps its layout immediately. Renaming a preset or changing only its audio selection preserves its confirmation and rule identity. Known USB devices remain selectable after disconnecting. Duplicate device names show identity hints. USB identity is Windows' device-instance identity, which can depend on the port for devices without a serial number.

DisplayMind updates saved preset, mirror, filter and rule references when a port or dock changes the Windows display path. An EDID serial identifies the monitor when available; a monitor without a serial can use its vendor/model only when that model is unique among both saved and connected monitors. Conflicting identities, duplicate models and changes that would merge two rule conditions are left untouched. Older presets learn hardware identity while their original display path is connected.

Display/USB notifications, audio endpoint notifications and wake events trigger refreshes. Bursts are coalesced. A one-minute fallback covers missed notifications. A manual layout stays until connections change, the computer wakes, or rules change. Timers are otherwise limited to a settle/recovery/revert window.

## Sound

The Sound page saves output and input endpoints separately; **Don't change** leaves a side alone. Selection follows display verification. Bluetooth defaults in use are preserved, and the matching active preset takes over after those headphones disconnect. A user-selected replacement while the headphones remain connected is respected. Missing audio devices are skipped and reported; an audio failure does not revert a successful layout.

Windows distinguishes console, multimedia and communications defaults. Applying a selection handles those roles while protecting Bluetooth endpoints. Revert restores the separate previous defaults and works for audio-only changes. Endpoint enumeration and notifications use public CoreAudio interfaces. Setting Windows' default endpoint uses the OS PolicyConfig COM interface. DisplayMind reports an error if this interface fails.

## Wireless displays

The Windows equivalent uses **Miracast**, with Windows providing the sender and pairing UI. A connected Miracast display is recognized from the OS connector type. Capture it while connected, then use the Wireless page to verify the exact receiver name and its display. **Connect manually** disables automatic receiver connection for that preset. **Open Windows Cast (Win+K)** opens Windows' connection interface.

Automatic connection targets the English Windows **Cast/Connect** shell interface through UI Automation. Selection is restricted to the exact saved receiver, an actionable control inside that interface, and the Windows shell host. Duplicate names require a manual connection. Connect through Windows when the automatic control is unavailable. Connection and disconnection each wait up to thirty seconds for Windows to report the saved display. A stream with no saved receiver stays connected. Managed stream changes are journaled for recovery.

AirPlay-only receivers are not implemented by this Windows build: Windows' Miracast sender does not provide Apple's AirPlay protocol. Sidecar and audio-only casting are outside the original screen-streaming feature too. No third-party sender or driver is bundled.

## Updates

DisplayMind checks quietly at launch and then daily, and **Check for updates** (tray menu, the ••• menu, or the footer button) checks now. The feed is the GitHub releases list of `chere005/DisplayMind`; only the newest `windows-v<x.y.z>` release newer than the running version is offered (never `v*` Mac tags, drafts or prereleases). A native dialog shows the version and notes, download progress and the result, with **Download in browser** as a fallback. GitHub 403/429 answers back off until the reset time. The updater downloads `DisplayMind-Setup-<ver>-x64.exe` and its `.sha256` over HTTPS (WinHTTP), checks the hash and the setup's version resource, refuses while an apply or recovery is pending, then runs the setup with `/S /UPDATE /RELAUNCH` and quits. Only a copy installed by the setup updates itself. **Check for updates automatically** in the ••• menu turns the launch/daily checks off (`checkForUpdates` in `settings.json`; manual checks still work).

Windows binaries are not code-signed. The trust anchor is TLS to GitHub plus the published SHA-256, which catches corrupt or mismatched downloads but not a compromised release.

Testing hooks: `DISPLAYMIND_UPDATE_FEED=http://127.0.0.1:<port>` (loopback only; `<root>/releases`, `<root>/download/<tag>/<name>`) and the headless `DisplayMind.exe --install-update <result.json> --data-dir <dir>`; `tools/test-update.ps1` drives them against a local fixture server.

## Recovery and local data

Data lives in `%LOCALAPPDATA%\DisplayMind`. **Open data folder** in the ••• menu reveals the settings and recovery files. Presets, USB identities, display paths, receiver names and audio endpoint IDs stay local. There are no accounts or telemetry; the only network use is the update check described under Updates.

Settings are strict, versioned JSON (schema 2; schema 1 files from 0.3.0 migrate on first save, keeping a one-time copy as `settings.schema1.json`) and are written through an atomic replacement. Corrupt, duplicate or newer settings are preserved and editing is blocked instead of silently resetting the file. Mac display UUIDs and audio UIDs cannot be applied on Windows, so Mac settings are deliberately rejected.

Before any layout mutation the app records the previous configuration and starts an independent process. It waits for that process to acknowledge readiness. An interrupted/incomplete application is restored even if the GUI exits or hangs. A verified application stays if the GUI exits. Explicit Revert restores the previous display/audio configuration and known wireless sessions. A failed rollback keeps its `restoring-*.json` snapshot; **Retry recovery** in the preset/tray menu retries it and retains the failure history.

**Open at login** in the ••• menu registers this executable in the current user's Windows Run key. Keep the executable at a stable location when enabling it. Moving the app requires re-enabling that option from its new location.

## Build and checks

Install Visual Studio 2022 Build Tools with the **Desktop development with C++** workload and a Windows 10/11 SDK. The scripts run under Windows PowerShell 5.1 (`powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\build.ps1`) and PowerShell 7. No NuGet packages or downloads are needed to compile.

```powershell
.\tools\build.ps1 -Tests
.\tools\preflight.ps1
.\tools\package.ps1
.\tools\test-install.ps1   # installer, upgrade, guards, uninstall (redirected into %TEMP%)
.\tools\test-update.ps1    # updater against a loopback fixture feed
```

`tools/install.ps1` runs the packaged setup silently for the current user after preflight. `tools/test-install.ps1` runs the setup with a test-only `/TESTROOT=<folder in %TEMP%>` redirect, so the install, data and Start menu folders and the uninstall/Run registry keys (under `HKCU\Software\DisplayMind-Test`) stay away from the real ones.

The Windows release lane is `tools/dtp.ps1 -Summary "<what this release changes>"` (`-DryRun` prints the plan; the summary becomes the commit subject and the release notes). It runs preflight, installer and updater checks and packaging, commits only Windows changes, creates the `windows-vX.Y.Z` tag, pushes main and the tag atomically through whatever origin URL is configured (HTTPS works), creates the GitHub release with `--latest=false` carrying the setup exe, the ZIP and both `.sha256` files, then installs silently. Windows tags and versions are independent of macOS tags.

For hosted checks, dispatch `windows-preflight.yml` on the release branch. It runs `tools/dtp.ps1 -PrepareOnly` and stages the installer, ZIP and both checksums plus light and dark tray and update previews in a new draft. Review the previews, remove the PNGs, and check the draft target and checksums before tagging and publishing with `--latest=false`. The workflow never publishes, tags or installs a live copy.

The build produces `dist\DisplayMind.exe`. Preflight writes reports and light and dark previews under `artifacts`. Packaging verifies the tested executable's hash and builds `dist\DisplayMind-Setup-3.0.0-x64.exe` (payload embedded as resources, built with MSBuild only) and `dist\DisplayMind-Windows-3.0.0-x64.zip` (app, license, notices and Windows source), each with a `.sha256`.

The taskbar, tray and app windows share `Resources/App.ico`. After a logo change, run `node tools/make-icon.cjs` from the Windows directory: MindSuite's `tools/make-app-icons.mjs` (a sibling checkout) draws the ICO from `assets/logo.svg` with every size Windows asks for (16, 20, 24, 32, 40, 48, 64, 128, 256 px). In a full checkout, preflight uses Node.js to check the sizes, the built app and, with MindSuite beside it, each picture against the logo. The portable source archive builds with the checked-in ICO.

Fixture-based coverage includes configuration validation, strict JSON and atomic persistence, display-source assignment/mirroring, connection priority/settling, Bluetooth policy, retries and failed verification, exact wireless identities, independent-process recovery, and native UI controls through Apply/Keep/Revert. Preview and UI-test modes cannot reach the live backend.

Hardware diagnostics read connected display modes, USB identities and audio endpoints and submit the current plan with **SDC_VALIDATE only**. Windows can deny that validation to an agent, sandbox or remote session even when enumeration works; the report records that restriction. Automated checks do not exercise live GPU reconfiguration, audio default changes, physical Miracast projection or login registration. Those operations therefore are not claimed as hardware-verified by the fixture suite.

Useful commands:

```powershell
.\dist\DisplayMind.exe --preview --dark
.\dist\DisplayMind.exe --render-preview C:\temp\displaymind.png --editor --light
.\dist\DisplayMind.exe --ui-self-test C:\temp\ui-tests.json
.\dist\DisplayMind.exe --diagnostics C:\temp\hardware.json
```

Additional preview states: `--rules`, `--rule-editor`, `--editor --sound`, `--editor --wireless`, `--empty`, `--pending`, `--unavailable`, `--long`, `--many`, `--folders`, `--menu <tray|more|move|folder|place> [--update] [--pending] [--flat] [--hide-folder]` (with `--render-preview`: the rows of the real menu, drawn by the code that draws them on screen) and `--update-dialog <state>`. The setup renders its pages with `DisplayMind-Setup.exe --preview <welcome|upgrade|installing|done|error|busy|uninstall|uninstalling|removed> [--dark] --render <png>`. Previews use synthetic data in a separate temporary directory. `--data-dir <folder>` selects a data folder explicitly.

## Implementation and source

| Concern | Native Windows mechanism |
|---|---|
| Identity, positions, rotation, cloning and refresh | QueryDisplayConfig / DisplayConfigGetDeviceInfo / SetDisplayConfig and monitor EDID via SetupAPI |
| Driver-reported mode choices | EnumDisplaySettingsEx |
| USB/dock identity | SetupAPI device-instance IDs |
| Connection and wake events | WM_DEVICECHANGE, device-interface registration, WM_DISPLAYCHANGE, WM_POWERBROADCAST |
| Audio endpoints and events | IMMDeviceEnumerator and IMMNotificationClient |
| Default audio endpoints | Isolated PolicyConfig COM adapter |
| Wireless transport | Windows Miracast sender and scoped UI Automation of Cast/Connect |
| Native interface | Win32 controls, GDI+, per-monitor DPI awareness and Shell_NotifyIcon |
| Recovery and storage | Separate native process, named mutexes, flushed atomic JSON files |

The original Windows port used the macOS 0.11.0 source archive. Windows 1.9.0 follows macOS 1.9.0: preset folders in the tray menu with a per-folder visibility switch, contrast-aware lavender headings, bundled license and notices, the new description and the in-app updater. Windows 1.10.0 follows macOS 1.10.0: setup shows the MIT license, and the taskbar, system tray and app windows carry the current silver mark. Not ported: the macOS AirPlay fixes (Windows uses Miracast), the dmg/notarization pipeline and the Developer ID team check (replaced by the SHA-256 check above), and forced dark native menus (the OS tray menu keeps the system look; the heading colour adapts to its background). `SOURCE.json` records provenance. Both versions retain the repository's MIT license.

Microsoft references: [SetDisplayConfig](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setdisplayconfig), [QueryDisplayConfig](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-querydisplayconfig), [CoreAudio endpoint notifications](https://learn.microsoft.com/en-us/windows/win32/api/mmdeviceapi/nn-mmdeviceapi-immnotificationclient), and [Miracast support](https://learn.microsoft.com/en-us/windows-hardware/drivers/display/wireless-displays--miracast-).
