# DisplayMind

Easily switch between different display configurations. More well tested on Mac than Windows.

<img src="assets/logo-preview.png" width="128" alt="DisplayMind silver DM logo">

![DisplayMind](docs/displaymind.png)

## Quick start / Install

On the [Releases](https://github.com/chere005/DisplayMind/releases) page, choose `DisplayMind-<version>.dmg` for Apple silicon or `DisplayMind-<version>-intel.dmg` for Intel, then drag DisplayMind to Applications. Windows builds are the `windows-v` releases; see [DisplayMind for Windows](Windows/README.md). Both update themselves.

## Platforms

- macOS 13 or later (Apple silicon and Intel)
- Windows 10 and 11 (x64)

## Key features

- Capture the current layout as a preset: rotation, resolution, refresh rate, main display, positions and mirroring.
- Switch presets from the window or the menu bar, with 10 seconds to revert.
- Connection rules apply a preset by themselves when a display or dock comes or goes.
- Recognises the same monitor after a dock gives it a new identity.
- Presets can also connect an AirPlay display and choose sound devices.
- A separate watchdog undoes a change that never finishes.

![Rule editor: apply a preset when the desk dock is connected](docs/rule-editor.png)

## Tech stack

- **macOS:** Swift 5.9 and SwiftUI as a Swift package, with no downloaded dependencies. Display control is a bundled build of [displayplacer](https://github.com/jakehilborn/displayplacer/tree/v1.4.0).
- **Windows:** native C++20 and Win32, built with MSBuild.
- Settings are local JSON files; there is no account and no analytics.

## Building

macOS needs Xcode with Swift 5.9 or later:

```sh
tools/preflight.sh    # build, tests, read-only diagnostics
tools/install.sh      # install into /Applications
```

The app is `dist/DisplayMind.app`. Windows needs Visual Studio 2022 Build Tools; from `Windows/`:

```powershell
.\tools\build.ps1 -Tests
```

Signing, notarized disk images and releases are in the [guide](docs/GUIDE.md#build).

## Documentation

- [docs/GUIDE.md](docs/GUIDE.md): using presets and rules, AirPlay, sound, storage, compatibility and development.
- [Windows/README.md](Windows/README.md): the Windows app.

## Contributing

[MIT License](LICENSE). The bundled displayplacer has its own [MIT License](Vendor/displayplacer/LICENSE).
