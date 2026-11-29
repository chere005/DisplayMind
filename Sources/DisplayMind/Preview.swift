import AppKit
import SwiftUI
import DisplayMindCore

/// Offscreen renders of every screen and state, for looking at the interface without opening a window.
/// Uses synthetic data (or a copied settings file) and fake services: never reads or changes live displays or sound.
///
///     DisplayMind --render-preview out.png [--dark] [--size 1080x760] [--scale 2] [--show [--light]]
///         [--rules | --editor | --rule-editor] [--settings copy.json] [--select N] [--display N]
///         [--airplay] [--airplay-allowed] [--receivers] [--pending] [--empty] [--busy] [--unavailable] [--unconfirmed]
///         [--paused] [--long] [--many] [--no-sound] [--no-rules] [--invalid] [--renaming]
///         [--folders] [--collapsed] [--filter-display N | --filter-empty] [--folder-editor [--new-folder]]
///         [--filter-displays 0,1] [--match-any] [--filter-panel]
///         [--update idle|available|checking|current|installing|relaunching|failed|unreachable|limited]
@MainActor enum Preview {
    static func run(_ args: [String], output: String) -> Never {
        func has(_ flag: String) -> Bool { args.contains(flag) }
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // On screen the window follows the system unless told; a render defaults to the light appearance.
        let appearance: NSAppearance? = has("--dark") ? NSAppearance(named: .darkAqua) : has("--light") || !has("--show") ? NSAppearance(named: .aqua) : nil
        app.appearance = appearance
        let hardware = HardwareProvider(devices: { [] }, connectedDisplayIDs: { [] }, nameDisplays: { $0 })
        let allowed = has("--airplay-allowed")
        let airPlay = AirPlayActions(authorized: { allowed }, requireAccess: {}, requestAccess: {}, receivers: { [] }, setConnected: { _, _, _ in })
        // The helper is a command that only fails, so nothing a preview does can reach the real displays.
        let store = Store(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DisplayMind-preview"), demo: true,
                          backend: DisplayBackend(helper: URL(fileURLWithPath: "/usr/bin/false")), hardware: hardware, airPlay: airPlay, notifier: .none, launchWatchdog: { _ in }, windowVisible: { true }, background: false)
        if let path = value("--settings") {
            do {
                store.settings = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                let connected = store.settings.presets.first?.displays ?? []
                store.displays = connected.map { ConnectedDisplay(setting: $0, modes: [$0.mode], builtIn: $0.name.lowercased().contains("built-in")) }
                store.devices = connected.map { Device(id: "display:\($0.id)", name: $0.name, kind: .display) } + [Device(id: "usb:demo", name: "Desk dock", kind: .usb)]
                store.status = "\(connected.count) displays connected"
            } catch { fputs("Could not read \(path): \(error)\n", stderr); exit(1) }
        }
        if has("--long") {
            for i in store.settings.presets.indices { store.settings.presets[i].name = "A deliberately long preset name that should truncate, number \(i + 1)" }
            for i in store.settings.presets.indices { for j in store.settings.presets[i].displays.indices { store.settings.presets[i].displays[j].name = "LG UltraFine 5K Thunderbolt Display with a long name \(j + 1)" } }
            for i in store.settings.rules.indices { store.settings.rules[i].name = "When the very long-named Thunderbolt dock and its many peripherals are connected at the office desk" }
            store.displays = store.displays.enumerated().map { i, d in var c = d; c.setting.name = "LG UltraFine 5K Thunderbolt Display with a long name \(i + 1)"; return c }
            store.devices = store.devices.map { Device(id: $0.id, name: $0.name + " with a very long product description string", kind: $0.kind) }
            store.status = "Automatically applied A deliberately long preset name that should truncate. Sound output Studio Display Speakers is not connected."
        }
        if has("--many"), let first = store.settings.presets.first {
            store.settings.presets += (1...14).map { Preset(name: "Preset \($0 + 3)", displays: first.displays, confirmed: true) }
            store.settings.rules += (1...5).map { ConnectionRule(name: "Rule \($0 + 1)", presetID: first.id, requiredDevices: [store.devices.last!], absentDevices: $0 % 2 == 0 ? [store.devices[0]] : [], enabled: $0 != 3) }
            store.devices += (1...9).map { Device(id: "usb:extra\($0)", name: ["Keyboard", "Trackpad", "Webcam", "USB3.1 Hub", "Audio Interface", "Card Reader", "Ethernet Adapter", "Stream Deck", "Wacom One 12"][$0 - 1], kind: .usb) }
        }
        if has("--folders") {
            if !has("--settings"), let first = store.settings.presets.first, let screen = first.displays.first {
                var portrait = screen
                portrait.name = "Portrait tablet"; portrait.mode = DisplayMode(width: 1080, height: 1920, hertz: 60)
                portrait.rotation = 90; portrait.x = 0; portrait.y = 0; portrait.mirrorOf = nil
                store.settings.presets.append(Preset(name: "Tablet in portrait", displays: [portrait], confirmed: true))
                var mirrored = first.displays
                for i in mirrored.indices.dropFirst() { mirrored[i].mirrorOf = mirrored[0].id }
                store.settings.presets.append(Preset(name: "Mirrored presentation", displays: mirrored, confirmed: true))
            }
            let desk = PresetFolder(name: has("--long") ? "Office layouts with a deliberately long folder name" : "Desk setups", collapsed: has("--collapsed"))
            let drawing = PresetFolder(name: "Drawing")
            store.settings.presetFolders = [desk, drawing, PresetFolder(name: "Other layouts")]
            for i in store.settings.presets.indices {
                store.settings.presets[i].folderID = i % 3 == 0 ? desk.id : i % 3 == 1 ? drawing.id : nil
            }
        }
        if has("--no-rules") { store.settings.rules = [] }
        if has("--no-sound") { for i in store.settings.presets.indices { store.settings.presets[i].audio = nil } }
        if has("--empty") { store.settings.presets = []; store.settings.rules = [] }
        let selected = min(max(0, Int(value("--select") ?? "") ?? 0), max(0, store.settings.presets.count - 1))
        store.selectedPresetID = store.settings.presets.indices.contains(selected) ? store.settings.presets[selected].id : nil
        if has("--airplay"), store.settings.presets.indices.contains(selected), store.settings.presets[selected].displays.count > 1 {
            store.settings.presets[selected].airPlay = AirPlayDestination(receiverName: "Living Room TV", displayID: store.settings.presets[selected].displays[1].id)
        }
        if has("--receivers") {
            store.airPlayReceivers = [AirPlayReceiver(id: "screen-mirroring-device-1", name: "Living Room TV", selected: false), AirPlayReceiver(id: "screen-mirroring-device-2", name: "Office Apple TV", selected: true)]
        }
        if has("--unconfirmed") { for i in store.settings.presets.indices { store.settings.presets[i].confirmed = false } }
        if has("--paused") { store.settings.automationEnabled = false }
        if has("--unavailable") { store.displays = Array(store.displays.prefix(1)); store.devices = store.devices.filter { $0.kind == .usb }; store.status = "1 display connected" }
        if has("--rules") { store.showRules = true }
        if has("--busy") { store.busy = true; store.status = "Applying \(store.selectedPreset?.name ?? "preset")…" }
        if has("--pending"), let preset = store.selectedPreset {
            store.pending = Store.PendingChange(journal: RecoveryJournal(deadline: Date().addingTimeInterval(7), previous: preset.displays), preset: preset)
            store.secondsRemaining = 7; store.status = "Applied \(preset.name). Revert within 10 seconds if it is wrong."
        }
        var monitorFilter: Set<String> = []
        let matchMode: PresetOrganization.MatchMode = has("--match-any") ? .any : .all
        let monitors = PresetOrganization.monitors(presets: store.settings.presets, connected: store.displays)
        if let index = value("--filter-display").flatMap(Int.init) {
            if monitors.indices.contains(index) { monitorFilter.insert(monitors[index].id) }
        }
        if let indexes = value("--filter-displays")?.split(separator: ",").compactMap({ Int($0) }) {
            for index in indexes where monitors.indices.contains(index) { monitorFilter.insert(monitors[index].id) }
        }
        if has("--filter-empty") {
            let extra = DisplaySetting(id: "00000000-0000-0000-0000-000000000099", name: "Projector", mode: DisplayMode(width: 1920, height: 1080))
            store.displays.append(ConnectedDisplay(setting: extra, modes: [extra.mode]))
            monitorFilter = [extra.id]
        }
        let renaming = has("--renaming") ? store.selectedPresetID : nil
        let renameText = renaming != nil && has("--invalid") ? "" : nil
        let renameError = renaming != nil && has("--invalid") ? "Give this preset a name." : nil
        if let renaming, let folderID = store.settings.presets.first(where: { $0.id == renaming })?.folderID,
           let index = store.settings.presetFolders?.firstIndex(where: { $0.id == folderID }) {
            store.settings.presetFolders?[index].collapsed = false
        }
        var size = NSSize(width: 1080, height: 760)
        if let text = value("--size")?.split(separator: "x").compactMap({ Double($0) }), text.count == 2 { size = NSSize(width: text[0], height: text[1]) }
        let content: AnyView
        if let name = value("--update") {
            let feed = UpdateFeed.github
            let update = ReleaseUpdate(version: "1.1.0", tag: "v1.1.0", downloadURL: feed.asset(tag: "v1.1.0", name: "DisplayMind-1.1.0.dmg"),
                                       checksumURL: feed.asset(tag: "v1.1.0", name: "DisplayMind-1.1.0.dmg.sha256"))
            let reason = has("--long")
                ? "The update is not signed by DisplayMind’s developer (team 2LGYTL3FSJ): code failed to satisfy specified code requirement(s) for /Applications/.DisplayMind.app.new.12345 with a deliberately long explanation from Gatekeeper"
                : "The downloaded DisplayMind-1.1.0.dmg does not match its published SHA-256 checksum, so it was discarded."
            let phases: [String: UpdateChecker.Phase] = [
                "idle": .idle, "available": .available(update), "checking": .checking, "current": .current,
                "installing": .installing(update, .verifying), "relaunching": .relaunching(update),
                "failed": .failed(reason, update), "unreachable": .unreachable,
                "limited": .limited(until: Calendar.current.date(bySettingHour: 15, minute: 40, second: 0, of: Date()) ?? Date())]
            guard let phase = phases[name] else { fputs("Unknown --update state \(name)\n", stderr); exit(2) }
            content = AnyView(UpdatePanel(checker: UpdateChecker(previewPhase: phase, installedVersion: "1.0.0"))
                .background(Color(nsColor: .windowBackgroundColor)))
        } else if has("--filter-panel") {
            content = AnyView(PresetMonitorFilterPanel(monitors: PresetOrganization.monitors(presets: store.settings.presets, connected: store.displays),
                                                      selected: .constant(monitorFilter), matching: .constant(matchMode),
                                                      matchCount: PresetOrganization.filtered(store.settings.presets, monitorIDs: monitorFilter, matching: matchMode).count, done: {}))
        } else if has("--folder-editor") {
            content = AnyView(PresetFolderNameEditor(folder: has("--new-folder") ? nil : store.settings.presetFolders?.first,
                                                   validationError: has("--invalid") ? "A folder with that name already exists." : nil, cancel: {}, save: { _ in nil })
                .background(Color(nsColor: .windowBackgroundColor)))
        } else if has("--editor"), let preset = store.selectedPreset ?? store.settings.presets.first {
            let display = min(max(0, Int(value("--display") ?? "") ?? 0), preset.displays.count - 1)
            var draft = preset
            if has("--invalid"), draft.displays.count > 1 { draft.displays[1].x += 400 }
            content = AnyView(PresetEditor(store: store, original: draft, selected: draft.displays[display].id, validate: has("--invalid"), height: size.height))
        } else if has("--rule-editor"), let rule = store.settings.rules.first ?? store.settings.presets.first.map({ ConnectionRule(name: "Use \($0.name)", presetID: $0.id, requiredDevices: []) }) {
            content = AnyView(RuleEditor(store: store, original: rule))
        } else { content = AnyView(MainView(store: store, renaming: renaming, renameText: renameText, renameError: renameError,
                                          monitorFilter: monitorFilter, monitorMatchMode: matchMode)) }
        if has("--show") {
            // A real key window with the same synthetic store, for looking at live controls, menus and sheets.
            app.setActivationPolicy(.regular)
            let shown = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            shown.title = "DisplayMind Preview"
            shown.appearance = appearance
            shown.contentView = NSHostingView(rootView: MainView(store: store, renaming: renaming, renameText: renameText, renameError: renameError, monitorFilter: monitorFilter,
                                                              monitorMatchMode: matchMode,
                                                              folderEditing: has("--folder-editor"), newFolder: has("--new-folder")))
            shown.center()
            shown.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            if has("--editor"), let preset = store.selectedPreset { store.editorPreset = preset }
            if has("--rule-editor"), let rule = store.settings.rules.first { store.editorRule = rule }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: shown, queue: .main) { _ in exit(0) }
            app.run()
            exit(0)
        }
        app.finishLaunching()
        let view = NSHostingView(rootView: content)
        if has("--editor") || has("--rule-editor") || has("--folder-editor") || has("--filter-panel") || has("--update") { size = view.fittingSize }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        view.displayIfNeeded()
        let scale = max(1, min(3, Int(value("--scale") ?? "") ?? 2))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: URL(fileURLWithPath: output)); exit(0) }
        catch { fputs("\(error)\n", stderr); exit(1) }
    }
}
