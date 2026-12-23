import AppKit
import SwiftUI
import DisplayMindCore

struct DisplayMindCommands: Commands {
	@ObservedObject var store: Store
	@ObservedObject var updates: UpdateChecker

	var body: some Commands {
		CommandGroup(after: .appInfo) {
			UpdateMenuItems(updates: updates)
		}
		CommandGroup(replacing: .newItem) {
			CaptureLayoutMenuItem(store: store, shortcut: KeyboardShortcut("n"))
		}
		CommandGroup(after: .sidebar) {
			Button("Refresh Displays") { Task { await store.refresh() } }
				.keyboardShortcut("r")
				.disabled(!store.canRefreshDisplays)
			Button("Connection Rules") {
				store.openWindow?()
				store.showRules = true
			}
		}
		CommandMenu("Presets") {
			PresetMenuItems(store: store)
		}
		CommandGroup(replacing: .help) {
			Button("DisplayMind Help") {
				NSWorkspace.shared.open(URL(string: "https://github.com/chere005/DisplayMind#use")!)
			}
		}
	}
}

struct CaptureLayoutMenuItem: View {
	@ObservedObject var store: Store
	var shortcut: KeyboardShortcut? = nil
	@Environment(\.openWindow) private var openWindow

	var body: some View {
		Button("Capture Current Layout…") {
			DisplayMindWindow.open(using: openWindow)
			Task { await store.capture() }
		}
		.keyboardShortcut(shortcut)
		.disabled(!store.canStartLayoutCommand)
	}
}

struct PresetMenuItems: View {
	@ObservedObject var store: Store
	@ObservedObject private var folderPreferences = MenuBarFolderPreferences.shared
	private var groups: [PresetOrganization.Group] {
		PresetOrganization.groups(settings: store.settings)
			.filter { !$0.presets.isEmpty }
			.filter { group in group.folder.map { folderPreferences.isVisible(folderID: $0.id) } ?? true }
	}
	private func sectionHeader(_ title: String) -> Text {
		var attributed = AttributedString(title)
		attributed.foregroundColor = Branding.menuSection
		attributed.font = .custom("SourceSans3-SemiBold", size: 12)
		return Text(attributed)
	}

	var body: some View {
		if store.pending != nil {
			Button("Revert (\(store.secondsRemaining)s left)", action: store.revert)
			Button("Keep Now", action: store.keep)
			Divider()
		}
		ForEach(groups) { group in
			if group.id != groups.first?.id { Divider() }
			if let folder = group.folder {
				sectionHeader(folder.name)
			} else if !(store.settings.presetFolders ?? []).isEmpty {
				sectionHeader("Ungrouped")
			}
			ForEach(group.presets) { preset in
				Button { Task { await store.apply(preset) } } label: {
					if store.isActive(preset) { Label(preset.name, systemImage: "checkmark") }
					else { Text(preset.name) }
				}.disabled(!store.canStartLayoutCommand || store.unavailable(preset) != nil)
			}
		}
		if store.settings.presets.isEmpty { Text("No presets yet") }
		else if groups.isEmpty { Text("No preset sections shown") }
		if !store.settings.rules.isEmpty {
			Divider()
			Toggle("Automatic Switching", isOn: Binding(get: { store.settings.automationEnabled }, set: store.toggleAutomation))
		}
	}
}

struct UpdateMenuItems: View {
	@ObservedObject var updates: UpdateChecker

	var body: some View {
		if let update = updates.available {
			Button("Install DisplayMind \(update.version)…") { updates.showAvailable() }
				.disabled(updates.busy)
		}
		// Enabled while a quiet check runs: choosing it opens the window on that check's result.
		Button("Check for Updates…") { updates.checkFromMenu() }
			.disabled(updates.installing)
	}
}
