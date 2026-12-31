<!-- AgentSuite:reference:begin -->
Read and follow the shared baseline at `~/GIT/AgentSuite/AGENTS.md` before working here.
If the checkout is elsewhere, locate `AgentSuite/AGENTS.md` beside this repository's main checkout.
The shared `dtp` and `tdtp` definitions, authorization, and installed result apply in every project and worktree; local lane details do not redefine them.
@~/GIT/AgentSuite/AGENTS.md
<!-- AgentSuite:reference:end -->

# DisplayMind

- Native SwiftUI macOS app; keep runtime local and state in `~/Library/Application Support/DisplayMind` (`DataFolder.resolve` moves a 0.4-era `~/DisplayMind` once).
- Run `tools/preflight.sh` after implementation; it serializes builds with `tools/heavy-lock.sh`.
- Never change the live display configuration during automated tests; use fixture backends and offscreen rendering.
- A verified manual apply stays unless it is reverted within 10 seconds; never switch back by a timer (Sean, 2026-11-10). The independent watchdog rolls back only an apply that never finished, or on Revert; keep it, and keep automatic rules limited to confirmed presets.
- Vendor changes must retain licensing and record the upstream revision and local changes in `Vendor/displayplacer/ORIGIN.md`.
- Release with `tools/tdtp.sh` (full preflight) or `tools/dtp.sh` (build, `--diagnostics`, watchdog check): bump minor, tag `vX.Y.0`, atomic push, install; `--dry-run` prints the mutating commands.
- Mac and Windows share one version number since 3.0.0 (Sean, 2026-12-27): every release ships both from the same commit, as `vX.Y.0` and `windows-vX.Y.0`. The Mac lane bumps only its own files, so first set `VERSION`, `Resources/Info.plist` (and its build number), `Windows/src/version.h`, `Windows/SOURCE.json` and `Windows/README.md` together; the lane then reuses that number.
- DisplayMind is part of MindSuite: the lane records each tag with the sibling MindSuite checkout's `tools/mindsuite-release.mjs` (MindSuite's minor goes up); a failed record ends the lane non-zero with the command to rerun.
- `tools/build.sh` signs with the only Developer ID Application identity (hardened runtime) when `DISPLAYMIND_SIGNING_IDENTITY` is unset, so the Accessibility grant survives rebuilds; `-` forces ad hoc.
- `tools/toolchain.sh` picks the Xcode and SDK. macOS chooses the app's look from the SDK stamped in the executable, so `build.sh` stamps and checks it, and a release refuses anything below 26.
- `tools/install.sh` updates an installed copy in place (quits and relaunches a running app, keeps the old bundle until `--diagnostics` passes) and refuses while the data folder holds `pending-change.json` or a `restoring-*.json` under 3 minutes old.
- Look at every screen you touch before releasing: `--render-preview` in `--dark` and light with the state flags in `Preview.swift`, and `--show` for live controls; never ship a view nobody has seen.
- A SwiftUI menu-style `Picker` is as wide as its longest item and ignores `frame`; use `PopUp`/`Segments` in `Controls.swift` wherever controls must line up or a name can be long.
- Standard controls keep the system accent; brand colour is `Branding.fill` (fills, with white text) and `Branding.text` (labels), never a root `.tint`.
- AirPlay control is Accessibility scripting of Control Center and its controls change between macOS releases: check them with `--airplay-probe` before changing `AirPlayController`, and test connect/disconnect with `--airplay-connect`/`--airplay-disconnect`, each launched through `open -n -g dist/DisplayMind.app --args …` so the app's own grant applies (a shell-launched binary is not trusted). macOS 27 hosts menu extras in MenuBarAgent (`com.apple.menuextra.screen-mirroring`) while the list stays in Control Center, and an open list never refreshes.
- Release builds target macOS 13 or later on Apple silicon and Intel; `tools/dmg.sh` notarizes, staples and publishes `DisplayMind-<version>.dmg` and `DisplayMind-<version>-intel.dmg` when `ASC_KEY_ID` and `ASC_ISSUER_ID` name an App Store Connect key or a notarytool keychain profile `DisplayMind` exists. Only Sean can create either; never publish an image that is not notarized.
- The in-app updater (`UpdateChecker.swift`, `UpdateInstaller.swift`) installs only a release whose dmg matches its `.sha256` and whose app is Developer ID team 2LGYTL3FSJ, the same bundle id, newer, notarized (spctl) and built with its helper for the running architecture; no Sparkle, no update key. Check it end to end with `DISPLAYMIND_UPDATE_FEED=http://127.0.0.1:<18100+> DISPLAYMIND_STATE_DIR=<scratch> <scratch copy>/Contents/MacOS/DisplayMind --install-update` against a local feed (`<root>/releases`, `<root>/download/<tag>/<name>`); never run `--install-update` on a build older than this updater (it ignores the flag and opens the GUI).
- A release with neither an App Store Connect key (`ASC_KEY_ID` and `ASC_ISSUER_ID`) nor a notarytool keychain profile fails before anything is tagged: every release must carry the notarized dmg the updater installs.
- Icons: `assets/icons/` holds the full set (iOS, Android foreground/background/monochrome, desktop, favicons, Apple touch, web 192/512), drawn from `assets/logo.svg` by `node ../MindSuite/tools/make-app-icons.mjs --svg assets/logo.svg --out assets/icons`; rerun it whenever the mark changes. The desktop build input keeps its own tool.
