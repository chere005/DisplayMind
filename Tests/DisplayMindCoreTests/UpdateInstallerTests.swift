import XCTest
@testable import DisplayMind

/// The in-place updater against disposable fixtures: a scratch "installed" bundle, fixture disk images served by
/// FixtureServer, and no network. Nothing here touches /Applications or the real data folder.
final class UpdateInstallerTests: XCTestCase {
	private var root: URL!
	private let feed = UpdateFeed.current(environment: ["DISPLAYMIND_UPDATE_FEED": "http://127.0.0.1:18100"])

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent("DisplayMind-updater-tests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Applications"), withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("state"), withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

	private var target: URL { root.appendingPathComponent("Applications/DisplayMind.app", isDirectory: true) }
	private var state: URL { root.appendingPathComponent("state", isDirectory: true) }

	/// A minimal app bundle; ad hoc signed so it has a (non-Developer ID) signature.
	@discardableResult
	private func makeApp(at url: URL, version: String, bundleID: String = "com.seancheren.DisplayMind") throws -> URL {
		let macOS = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
		try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
		let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version, "CFBundleExecutable": "DisplayMind",
		                            "CFBundlePackageType": "APPL", "CFBundleName": "DisplayMind"]
		try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
		let executable = macOS.appendingPathComponent("DisplayMind")
		try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
		XCTAssertEqual(UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", url.path], timeout: 60).status, 0)
		return url
	}

	/// A UDZO disk image holding DisplayMind.app (and the Applications link), as tools/dmg.sh lays it out.
	private func makeImage(version: String) throws -> (image: Data, checksum: Data) {
		let folder = root.appendingPathComponent("image-\(version)", isDirectory: true)
		try makeApp(at: folder.appendingPathComponent("DisplayMind.app"), version: version)
		try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")
		let dmg = root.appendingPathComponent("DisplayMind-\(version).dmg")
		let created = UpdateInstaller.run("/usr/bin/hdiutil", ["create", "-quiet", "-volname", "DisplayMind \(version)", "-srcfolder", folder.path,
		                                                       "-fs", "HFS+", "-format", "UDZO", dmg.path], timeout: 120)
		XCTAssertEqual(created.status, 0, created.output)
		let sum = try UpdateInstaller.sha256(of: dmg)
		return (try Data(contentsOf: dmg), Data("\(sum)  DisplayMind-\(version).dmg\n".utf8))
	}

	private func update(_ version: String) -> ReleaseUpdate {
		let tag = "v\(version)"
		return ReleaseUpdate(version: version, tag: tag, downloadURL: feed.asset(tag: tag, name: "DisplayMind-\(version).dmg"),
		                     checksumURL: feed.asset(tag: tag, name: "DisplayMind-\(version).dmg.sha256"))
	}

	private func installer(serving image: Data, checksum: Data, version: String, installed: String = "1.0.0") -> UpdateInstaller {
		let session = FixtureServer.session([
			"/download/v\(version)/DisplayMind-\(version).dmg": .init(status: 200, body: image),
			"/download/v\(version)/DisplayMind-\(version).dmg.sha256": .init(status: 200, body: checksum)])
		var installer = UpdateInstaller(target: target, bundleID: "com.seancheren.DisplayMind", installedVersion: installed, stateDirectories: [state])
		installer.session = session
		installer.diagnose = { _ in }
		return installer
	}

	private func installedVersion() -> String? {
		NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
	}

	private func leftovers() throws -> [String] {
		try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).filter { $0 != "DisplayMind.app" }
	}

	private func assertRefused(_ installer: UpdateInstaller, _ update: ReleaseUpdate, containing text: String,
	                           file: StaticString = #filePath, line: UInt = #line) async {
		do {
			_ = try await installer.install(update)
			XCTFail("the update was installed", file: file, line: line)
		} catch {
			let message = (error as? UpdateError)?.message ?? "\(error)"
			XCTAssertTrue(message.contains(text), message, file: file, line: line)
		}
		XCTAssertEqual(installedVersion(), "1.0.0", "the installed copy changed", file: file, line: line)
		XCTAssertEqual(try leftovers(), [], file: file, line: line)
	}

	func testATamperedDiskImageIsDiscardedBeforeItIsOpened() async throws {
		try makeApp(at: target, version: "1.0.0")
		let fixture = try makeImage(version: "1.1.0")
		var tampered = fixture.image
		tampered[tampered.count / 2] ^= 0x5a
		var installer = installer(serving: tampered, checksum: fixture.checksum, version: "1.1.0")
		installer.verifyApp = { _, _, _ in XCTFail("a tampered image must not get as far as the app") }
		await assertRefused(installer, update("1.1.0"), containing: "does not match its published SHA-256")

		// A checksum file naming another image, or not a checksum at all, is refused the same way.
		for checksum in ["\(String(repeating: "0", count: 64))  DisplayMind-1.0.0.dmg", "not a checksum", ""] {
			await assertRefused(self.installer(serving: fixture.image, checksum: Data(checksum.utf8), version: "1.1.0"), update("1.1.0"),
			                    containing: checksum.isEmpty ? "unexpected size" : "not in the expected form")
		}
	}

	func testAnAppNotSignedByTheDeveloperIsRefusedEvenWithAMatchingChecksum() async throws {
		try makeApp(at: target, version: "1.0.0")
		let fixture = try makeImage(version: "1.1.0")
		var installer = installer(serving: fixture.image, checksum: fixture.checksum, version: "1.1.0")
		installer.diagnose = { _ in XCTFail("an unsigned app must never be swapped in") }
		await assertRefused(installer, update("1.1.0"), containing: "not signed by DisplayMind’s developer (team 2LGYTL3FSJ)")
	}

	func testAVerifiedImageReplacesTheBundleInPlace() async throws {
		try makeApp(at: target, version: "1.0.0")
		let fixture = try makeImage(version: "1.1.0")
		var installer = installer(serving: fixture.image, checksum: fixture.checksum, version: "1.1.0")
		var checked: [String] = []
		installer.verifyApp = { app, installer, version in
			checked.append(version)
			XCTAssertEqual(app.deletingLastPathComponent(), installer.target.deletingLastPathComponent(), "staged beside the installed copy")
			XCTAssertEqual(NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String, version)
		}
		var diagnosed: [URL] = []
		installer.diagnose = { diagnosed.append($0) }
		var steps: [UpdateInstaller.Step] = []
		let previous = try await installer.install(update("1.1.0")) { steps.append($0) }
		XCTAssertEqual(checked, ["1.1.0"])
		XCTAssertEqual(diagnosed, [target])
		XCTAssertEqual(steps, [.downloading, .verifying, .replacing])
		XCTAssertEqual(installedVersion(), "1.1.0")
		XCTAssertEqual(NSDictionary(contentsOf: previous.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String, "1.0.0")
		XCTAssertEqual(try leftovers(), [previous.lastPathComponent])
	}

	func testFailedDiagnosticsPutTheOldCopyBack() async throws {
		try makeApp(at: target, version: "1.0.0")
		let fixture = try makeImage(version: "1.1.0")
		var installer = installer(serving: fixture.image, checksum: fixture.checksum, version: "1.1.0")
		installer.verifyApp = { _, _, _ in }
		installer.diagnose = { _ in throw UpdateError("The display helper would change the current layout") }
		await assertRefused(installer, update("1.1.0"), containing: "failed its self-check, so DisplayMind 1.0.0 was put back")
	}

	func testNoUpdateWhileADisplayChangeOrRestoreIsInFlight() async throws {
		try makeApp(at: target, version: "1.0.0")
		var installer = installer(serving: Data(), checksum: Data(), version: "1.1.0")
		installer.verifyApp = { _, _, _ in XCTFail("nothing may be downloaded") }

		let pending = state.appendingPathComponent("pending-change.json")
		try Data("{}".utf8).write(to: pending)
		await assertRefused(installer, update("1.1.0"), containing: "waiting to be kept or reverted")
		try FileManager.default.removeItem(at: pending)

		let restoring = state.appendingPathComponent("restoring-1.json")
		try Data("{}".utf8).write(to: restoring)
		await assertRefused(installer, update("1.1.0"), containing: "restoring a display layout")
		// A restore record older than three minutes is a kept failure, not one in flight.
		try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: restoring.path)
		XCTAssertNoThrow(try installer.checkState())
	}

	func testNotNewerAndUnwritableTargetsAreRefused() async throws {
		try makeApp(at: target, version: "1.0.0")
		await assertRefused(installer(serving: Data(), checksum: Data(), version: "1.0.0"), update("1.0.0"), containing: "not newer")

		var translocated = installer(serving: Data(), checksum: Data(), version: "1.1.0")
		translocated = UpdateInstaller(target: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/DisplayMind.app"),
		                               bundleID: translocated.bundleID, installedVersion: "1.0.0", stateDirectories: [])
		XCTAssertThrowsError(try translocated.checkTarget()) { XCTAssertTrue("\($0)".contains("Move it to Applications")) }
		let readOnly = UpdateInstaller(target: URL(fileURLWithPath: "/System/Applications/DisplayMind.app"), bundleID: "x", installedVersion: "1.0.0", stateDirectories: [])
		XCTAssertThrowsError(try readOnly.checkTarget())
	}

	func testMachOArchitectures() throws {
		func file(_ bytes: [UInt8]) throws -> URL {
			let url = root.appendingPathComponent(UUID().uuidString)
			try Data(bytes + [UInt8](repeating: 0, count: 64)).write(to: url)
			return url
		}
		let thinArm64: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]
		let thinIntel: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe, 0x07, 0x00, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00]
		let universal: [UInt8] = [0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 2,
		                          0x01, 0, 0, 0x07, 0, 0, 0, 3, 0, 0, 0x40, 0, 0, 0, 0x10, 0, 0, 0, 0, 14,
		                          0x01, 0, 0, 0x0c, 0, 0, 0, 0, 0, 0, 0x80, 0, 0, 0, 0x10, 0, 0, 0, 0, 14]
		XCTAssertEqual(UpdateInstaller.machOArchitectures(of: try file(thinArm64)), ["arm64"])
		XCTAssertEqual(UpdateInstaller.machOArchitectures(of: try file(thinIntel)), ["x86_64"])
		XCTAssertEqual(UpdateInstaller.machOArchitectures(of: try file(universal)), ["x86_64", "arm64"])
		XCTAssertNil(UpdateInstaller.machOArchitectures(of: try file(Array("#!/bin/sh\n".utf8))))

		let app = try makeApp(at: root.appendingPathComponent("Script.app"), version: "1.1.0")
		XCTAssertThrowsError(try UpdateInstaller.checkArchitectures(of: app)) { XCTAssertTrue("\($0)".contains("not a Mac executable")) }

		let main = app.appendingPathComponent("Contents/MacOS/DisplayMind")
		let helper = app.appendingPathComponent("Contents/MacOS/displayplacer")
		for (architecture, matching, wrong) in [(MacArchitecture.arm64, thinArm64, thinIntel), (.x86_64, thinIntel, thinArm64)] {
			try Data(matching).write(to: main)
			try Data(matching).write(to: helper)
			XCTAssertNoThrow(try UpdateInstaller.checkArchitectures(of: app, expected: architecture))
			try Data(wrong).write(to: helper)
			XCTAssertThrowsError(try UpdateInstaller.checkArchitectures(of: app, expected: architecture))
			try FileManager.default.removeItem(at: helper)
			XCTAssertThrowsError(try UpdateInstaller.checkArchitectures(of: app, expected: architecture))
		}
	}

	func testTheBundleMustBeThisAppAtTheAdvertisedNewerVersion() throws {
		let app = try makeApp(at: root.appendingPathComponent("Staged.app"), version: "1.1.0")
		let id = "com.seancheren.DisplayMind"
		XCTAssertNoThrow(try UpdateInstaller.checkBundle(of: app, bundleID: id, installedVersion: "1.0.0", expectedVersion: "1.1.0"))
		XCTAssertThrowsError(try UpdateInstaller.checkBundle(of: app, bundleID: "com.example.Other", installedVersion: "1.0.0", expectedVersion: "1.1.0")) {
			XCTAssertTrue("\($0)".contains("a different app"))
		}
		XCTAssertThrowsError(try UpdateInstaller.checkBundle(of: app, bundleID: id, installedVersion: "1.1.0", expectedVersion: "1.1.0")) {
			XCTAssertTrue("\($0)".contains("not newer"))
		}
		XCTAssertThrowsError(try UpdateInstaller.checkBundle(of: app, bundleID: id, installedVersion: "1.0.0", expectedVersion: "99.0.0")) {
			XCTAssertTrue("\($0)".contains("not the advertised 99.0.0"))
		}
		// An ad hoc signature is neither Developer ID nor notarized, whatever its Info.plist says.
		XCTAssertThrowsError(try UpdateInstaller.checkSignature(of: app, bundleID: id, teamID: UpdateInstaller.teamID))
		XCTAssertThrowsError(try UpdateInstaller.checkNotarization(of: app)) { XCTAssertTrue("\($0)".contains("not accept the update as notarized")) }
	}

	/// Opt-in: `DISPLAYMIND_NOTARIZED_APP=<path to a notarized release> swift test` runs every check against that copy, read-only.
	/// Never the installed app by default: a dev build from tools/install.sh is not notarized, and tests use disposable fixtures.
	func testANamedNotarizedReleasePassesEveryCheck() throws {
		guard let path = ProcessInfo.processInfo.environment["DISPLAYMIND_NOTARIZED_APP"], !path.isEmpty else {
			throw XCTSkip("set DISPLAYMIND_NOTARIZED_APP to a notarized DisplayMind.app to run this check")
		}
		let release = URL(fileURLWithPath: path)
		let version = try XCTUnwrap(NSDictionary(contentsOf: release.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String)
		let id = "com.seancheren.DisplayMind"
		XCTAssertNoThrow(try UpdateInstaller.verify(app: release, bundleID: id, teamID: UpdateInstaller.teamID, installedVersion: "0.9.0", expectedVersion: version))
		XCTAssertThrowsError(try UpdateInstaller.verify(app: release, bundleID: id, teamID: "ABCDE12345", installedVersion: "0.9.0", expectedVersion: version))
		XCTAssertThrowsError(try UpdateInstaller.verify(app: release, bundleID: "com.example.Other", teamID: UpdateInstaller.teamID, installedVersion: "0.9.0", expectedVersion: version))
	}
}
