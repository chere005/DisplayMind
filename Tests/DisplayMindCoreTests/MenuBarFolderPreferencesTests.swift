import XCTest
@testable import DisplayMind

final class MenuBarFolderPreferencesTests: XCTestCase {
	@MainActor func testFolderVisibilityDefaultsToShownAndPersistsOverrides() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DisplayMindMenuBarFolderPreferences-\(UUID())")
		defer { try? FileManager.default.removeItem(at: directory) }
		let folderID = UUID()

		let preferences = MenuBarFolderPreferences(directory: directory)
		XCTAssertTrue(preferences.isVisible(folderID: folderID))

		preferences.setVisible(false, folderID: folderID)
		XCTAssertFalse(preferences.isVisible(folderID: folderID))
		XCTAssertFalse(MenuBarFolderPreferences(directory: directory).isVisible(folderID: folderID))

		preferences.setVisible(true, folderID: folderID)
		XCTAssertTrue(MenuBarFolderPreferences(directory: directory).isVisible(folderID: folderID))
	}
}
