import Foundation

public struct AirPlayDestination: Codable, Equatable {
    public var receiverName: String
    public var displayID: String
    public var controlIdentifier: String?
    public init(receiverName: String, displayID: String, controlIdentifier: String? = nil) {
        self.receiverName = receiverName; self.displayID = displayID; self.controlIdentifier = controlIdentifier
    }
}

public struct AirPlayReceiver: Equatable, Identifiable {
    public var id: String
    public var name: String
    public var selected: Bool?
    public init(id: String, name: String, selected: Bool?) { self.id = id; self.name = name; self.selected = selected }
}

public enum AirPlaySelection {
    /// The receiver's own name from the name macOS gives its display: "plex’s Mac mini (AirPlay)" is the receiver "plex’s Mac mini".
    public static func receiverName(fromDisplay name: String) -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasSuffix(" (AirPlay)") ? String(text.dropLast(" (AirPlay)".count)) : text
    }
    /// Names compare without the display suffix, case, or the kind of apostrophe.
    public static func normalized(_ name: String) -> String {
        receiverName(fromDisplay: name).replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'").lowercased()
    }
    public static func receiver(for target: AirPlayDestination, in receivers: [AirPlayReceiver]) throws -> AirPlayReceiver? {
        // An identifier seen before, then the exact name, then the same name written another way. Never the first available receiver.
        if let identifier = target.controlIdentifier, let match = receivers.first(where: { $0.id == identifier }) { return match }
        for matches in [receivers.filter { $0.name == target.receiverName }, receivers.filter { normalized($0.name) == normalized(target.receiverName) }] where !matches.isEmpty {
            guard matches.count == 1 else { throw DisplayMindError("More than one AirPlay receiver is named \(target.receiverName). Choose the receiver with Find receivers.") }
            return matches[0]
        }
        return nil
    }
    public static func shouldPress(_ receiver: AirPlayReceiver, connecting: Bool) throws -> Bool {
        guard let selected = receiver.selected else {
            throw DisplayMindError("macOS did not report whether \(receiver.name) is connected. No AirPlay control was pressed.")
        }
        return selected != connecting
    }
}

public enum AirPlayConnection {
    /// Wait for the saved display UUID, not an unrelated display or a successful UI click.
    public static func ensure(_ target: AirPlayDestination, online: () -> Set<String>, start: () throws -> Void,
                              now: () -> Date = Date.init, wait: (TimeInterval) -> Void = Thread.sleep,
                              timeout: TimeInterval = 30) throws {
        if online().contains(target.displayID) { return }
        try start()
        let deadline = now().addingTimeInterval(timeout)
        while !online().contains(target.displayID) {
            guard now() < deadline else {
                throw DisplayMindError("\(target.receiverName) did not provide the saved display. Complete any AirPlay pairing prompt, or capture the preset again if its display identity changed.")
            }
            wait(0.25)
        }
    }
}

/// Which menu-bar extras open Screen Mirroring and Control Center. macOS 13–26 host them in Control Center;
/// macOS 27 moved every extra into MenuBarAgent and renamed Screen Mirroring's identifier.
public enum AirPlayMenuExtras {
    public static let hostBundleIdentifiers = ["com.apple.controlcenter", "com.apple.MenuBarAgent"]
    public static func isScreenMirroring(identifier: String, description: String) -> Bool {
        ["com.apple.menuextra.airplay", "com.apple.menuextra.screenmirroring", "com.apple.menuextra.screen-mirroring"].contains(identifier) ||
            description == "Screen Mirroring"
    }
    public static func isControlCenter(identifier: String, description: String) -> Bool {
        identifier == "com.apple.menuextra.controlcenter" || ["Control Center", "Control Centre"].contains(description)
    }
}

extension AirPlayConnection {
    /// The preset's receiver is already casting, but macOS gave its display a new id: use the live display instead of
    /// stopping it as unknown and connecting again. `online` maps each live AirPlay display id to its receiver's name.
    public static func adoptingLiveDisplay(_ preset: Preset, online: [String: String]) -> Preset {
        guard let target = preset.airPlay, online[target.displayID] == nil else { return preset }
        let live = online.filter { !$0.value.isEmpty && AirPlaySelection.normalized($0.value) == AirPlaySelection.normalized(target.receiverName) }
        guard live.count == 1, let id = live.first?.key, !preset.displays.contains(where: { $0.id == id }) else { return preset }
        var preset = preset
        for d in preset.displays.indices {
            if preset.displays[d].id == target.displayID { preset.displays[d].id = id }
            if preset.displays[d].mirrorOf == target.displayID { preset.displays[d].mirrorOf = id }
        }
        preset.airPlay?.displayID = id
        return preset
    }
}
