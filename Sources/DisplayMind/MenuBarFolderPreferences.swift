import Foundation
import Combine
import DisplayMindCore

/// Menu-bar visibility is a Mac-only presentation preference, separate from shared preset settings.
@MainActor final class MenuBarFolderPreferences: ObservableObject {
	static let shared = MenuBarFolderPreferences()
	private let fileURL: URL

	@Published private(set) var hiddenFolderIDs: Set<UUID>

	init(directory: URL = DataFolder.resolve()) {
		fileURL = directory.appendingPathComponent("menu-bar-folder-visibility.json")
		if let data = try? Data(contentsOf: fileURL),
		   let saved = try? JSONDecoder().decode([UUID].self, from: data) {
			hiddenFolderIDs = Set(saved)
		} else {
			hiddenFolderIDs = []
		}
	}

	func isVisible(folderID: UUID) -> Bool {
		!hiddenFolderIDs.contains(folderID)
	}

	func setVisible(_ visible: Bool, folderID: UUID) {
		var updated = hiddenFolderIDs
		if visible { updated.remove(folderID) }
		else { updated.insert(folderID) }
		guard updated != hiddenFolderIDs else { return }
		do {
			try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
			let saved = updated.sorted { $0.uuidString < $1.uuidString }
			try JSONEncoder().encode(saved).write(to: fileURL, options: .atomic)
			hiddenFolderIDs = updated
		} catch {
			fputs("DisplayMind could not save menu-bar folder visibility: \(error.localizedDescription)\n", stderr)
		}
	}
}
