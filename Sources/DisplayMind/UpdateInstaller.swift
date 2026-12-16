import CryptoKit
import Darwin
import Foundation
import Security

struct UpdateError: Error, Equatable, CustomStringConvertible {
	let message: String
	init(_ message: String) { self.message = message }
	var description: String { message }
}

/// Installs a published release over this copy of DisplayMind, the way `tools/install.sh` updates an installed copy:
/// download the disk image and its `.sha256`, compare them, copy the app out of the image next to the installed one,
/// require the same Developer ID team, bundle id, the advertised (newer) version, Apple's notarization and matching native
/// code, refuse while a display change or restore is in flight, swap the bundles atomically, and put the old one back
/// if the new one fails `--diagnostics`. No update key and no third-party framework: the Developer ID signature and
/// notarization are the trust anchor, the checksum guards the download.
struct UpdateInstaller {
	enum Step: Equatable {
		case downloading, verifying, replacing
		var text: String {
			switch self {
			case .downloading: return "Downloading the disk image…"
			case .verifying: return "Checking the signature, notarization and checksum…"
			case .replacing: return "Replacing DisplayMind…"
			}
		}
	}

	static let teamID = "2LGYTL3FSJ"

	/// The installed bundle that is replaced.
	let target: URL
	let bundleID: String
	let installedVersion: String
	/// Folders whose `pending-change.json` or fresh `restoring-*.json` block an update (as in tools/install.sh).
	var stateDirectories: [URL]
	var session: URLSession = .shared
	var teamID = UpdateInstaller.teamID
	/// Checks the app copied out of the image; tests replace it to reach the swap with an unsigned fixture.
	var verifyApp: (_ app: URL, _ installer: UpdateInstaller, _ version: String) throws -> Void = { app, installer, version in
		try UpdateInstaller.verify(app: app, bundleID: installer.bundleID, teamID: installer.teamID,
		                           installedVersion: installer.installedVersion, expectedVersion: version)
	}
	/// Runs the new copy's read-only `--diagnostics`; a failure puts the old copy back.
	var diagnose: (_ app: URL) throws -> Void = UpdateInstaller.runDiagnostics

	static func forRunningApp(installedVersion: String) -> UpdateInstaller {
		let environment = ProcessInfo.processInfo.environment
		let directories: [URL]
		if let state = environment["DISPLAYMIND_STATE_DIR"], !state.isEmpty {
			directories = [URL(fileURLWithPath: state, isDirectory: true)]
		} else {
			let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
			directories = [support.appendingPathComponent("DisplayMind", isDirectory: true),
			               FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("DisplayMind", isDirectory: true)]
		}
		return UpdateInstaller(target: Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier ?? "com.seancheren.DisplayMind",
		                       installedVersion: installedVersion, stateDirectories: directories)
	}

	/// Installs `update` over `target` and returns where the previous bundle now sits; remove it once this process has exited.
	func install(_ update: ReleaseUpdate, progress: @escaping (Step) -> Void = { _ in }) async throws -> URL {
		let fileManager = FileManager.default
		try checkTarget()
		try checkState()
		guard ReleaseUpdate.isNewer(update.version, than: installedVersion) else {
			throw UpdateError("DisplayMind \(update.version) is not newer than the installed \(installedVersion).")
		}
		progress(.downloading)
		let work = fileManager.temporaryDirectory.appendingPathComponent("DisplayMind-update-\(UUID().uuidString)", isDirectory: true)
		try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
		defer { try? fileManager.removeItem(at: work) }
		let image = work.appendingPathComponent(update.diskImageName)
		let checksum = work.appendingPathComponent(update.diskImageName + ".sha256")
		try await download(update.downloadURL, to: image, limit: 300 << 20)
		try await download(update.checksumURL, to: checksum, limit: 4096)

		progress(.verifying)
		try Self.checkChecksum(of: image, against: Data(contentsOf: checksum), name: update.diskImageName)
		let parent = target.deletingLastPathComponent()
		let staged = parent.appendingPathComponent(".DisplayMind.app.new.\(getpid())", isDirectory: true)
		try? fileManager.removeItem(at: staged)
		do {
			try Self.copyApp(from: image, mountpoint: work.appendingPathComponent("mount", isDirectory: true), to: staged)
			try verifyApp(staged, self, update.version)
			progress(.replacing)
			try checkState()
			return try replace(with: staged)
		} catch {
			try? fileManager.removeItem(at: staged)
			throw error
		}
	}

	// MARK: - Before anything is downloaded

	func checkTarget() throws {
		guard target.pathExtension == "app" else {
			throw UpdateError("This copy of DisplayMind is not an app bundle, so it can’t update itself.")
		}
		let values = try? target.resourceValues(forKeys: [.volumeIsReadOnlyKey])
		if target.path.contains("/AppTranslocation/") || values?.volumeIsReadOnly == true {
			throw UpdateError("DisplayMind is running from a disk image or a quarantined location. Move it to Applications, open it from there, and update again.")
		}
		let parent = target.deletingLastPathComponent()
		guard FileManager.default.isWritableFile(atPath: parent.path) else {
			throw UpdateError("DisplayMind can’t write to \(parent.path). Download the update in your browser and install it from the disk image.")
		}
	}

	/// Same rule as tools/install.sh: never while a change waits for Keep/Revert or a restore runs.
	func checkState(now: Date = Date()) throws {
		let fileManager = FileManager.default
		for directory in stateDirectories {
			if fileManager.fileExists(atPath: directory.appendingPathComponent("pending-change.json").path) {
				throw UpdateError("A display change is waiting to be kept or reverted. Keep or revert it, then install the update.")
			}
			let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
			for file in files where file.lastPathComponent.hasPrefix("restoring-") && file.pathExtension == "json" {
				let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
				if now.timeIntervalSince(modified) < 3 * 60 {
					throw UpdateError("DisplayMind is restoring a display layout. Install the update when it has finished.")
				}
			}
		}
	}

	// MARK: - Download and checksum

	private func download(_ url: URL, to destination: URL, limit: Int) async throws {
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
		request.setValue("DisplayMind-updater", forHTTPHeaderField: "User-Agent")
		let (file, response) = try await session.download(for: request)
		defer { try? FileManager.default.removeItem(at: file) }
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0
		if status == 403 || status == 429 { throw UpdateError("GitHub is limiting downloads right now. Try again later.") }
		guard status == 200 else { throw UpdateError("Downloading \(url.lastPathComponent) failed (HTTP \(status)).") }
		let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
		guard size > 0, size <= limit else { throw UpdateError("\(url.lastPathComponent) has an unexpected size (\(size) bytes).") }
		try? FileManager.default.removeItem(at: destination)
		try FileManager.default.moveItem(at: file, to: destination)
	}

	/// `<64 hex digits>  disk-image-filename`, as tools/dmg.sh writes it.
	static func checkChecksum(of file: URL, against published: Data, name: String) throws {
		let fields = String(decoding: published, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
		let hexDigits = Set("0123456789abcdef")
		guard fields.count == 2, fields[0].count == 64, fields[0].lowercased().allSatisfy(hexDigits.contains),
		      fields[1] == name || fields[1] == "*" + name else {
			throw UpdateError("The published checksum for \(name) is not in the expected form.")
		}
		guard try sha256(of: file) == fields[0].lowercased() else {
			throw UpdateError("The downloaded \(name) does not match its published SHA-256 checksum, so it was discarded.")
		}
	}

	static func sha256(of file: URL) throws -> String {
		let handle = try FileHandle(forReadingFrom: file)
		defer { try? handle.close() }
		var hash = SHA256()
		while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
		return hash.finalize().map { String(format: "%02x", $0) }.joined()
	}

	// MARK: - Disk image

	/// Mounts the image read-only and out of sight, copies `DisplayMind.app` from its top level, and detaches it.
	static func copyApp(from image: URL, mountpoint: URL, to staged: URL) throws {
		try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: true)
		let attach = run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mountpoint.path, image.path], timeout: 120)
		guard attach.status == 0 else { throw UpdateError("The disk image could not be opened: \(attach.output.suffix(300))") }
		defer {
			if run("/usr/bin/hdiutil", ["detach", "-quiet", mountpoint.path], timeout: 60).status != 0 {
				_ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mountpoint.path], timeout: 60)
			}
		}
		let app = mountpoint.appendingPathComponent("DisplayMind.app", isDirectory: true)
		let values = try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
		guard values?.isDirectory == true, values?.isSymbolicLink == false else {
			throw UpdateError("The disk image does not contain DisplayMind.app.")
		}
		let copy = run("/usr/bin/ditto", [app.path, staged.path], timeout: 120)
		guard copy.status == 0 else { throw UpdateError("Copying the update failed: \(copy.output.suffix(300))") }
	}

	// MARK: - The new app

	/// Everything the new bundle must be before it replaces this one.
	static func verify(app: URL, bundleID: String, teamID: String, installedVersion: String, expectedVersion: String,
	                   assessNotarization: Bool = true) throws {
		try checkSignature(of: app, bundleID: bundleID, teamID: teamID)
		try checkBundle(of: app, bundleID: bundleID, installedVersion: installedVersion, expectedVersion: expectedVersion)
		try checkArchitectures(of: app)
		if assessNotarization { try checkNotarization(of: app) }
	}

	/// The staged app is this app (`bundleID`), at the advertised version, and newer than the installed copy.
	static func checkBundle(of app: URL, bundleID: String, installedVersion: String, expectedVersion: String) throws {
		guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
			throw UpdateError("The update has no readable Info.plist.")
		}
		let identifier = info["CFBundleIdentifier"] as? String
		guard identifier == bundleID else { throw UpdateError("The update is a different app (\(identifier ?? "no bundle id")), not \(bundleID).") }
		let version = info["CFBundleShortVersionString"] as? String ?? ""
		guard version == expectedVersion else { throw UpdateError("The disk image holds DisplayMind \(version), not the advertised \(expectedVersion).") }
		guard ReleaseUpdate.isNewer(version, than: installedVersion) else {
			throw UpdateError("DisplayMind \(version) is not newer than the installed \(installedVersion).")
		}
	}

	/// A valid, strict, all-architecture, nested-code signature from a Developer ID Application certificate of `teamID`.
	static func checkSignature(of app: URL, bundleID: String, teamID: String) throws {
		var code: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
			throw UpdateError("The update’s code signature could not be read.")
		}
		let text = "identifier \"\(bundleID)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
			+ " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(teamID)\""
		var requirement: SecRequirement?
		guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
			throw UpdateError("The signing requirement could not be built.")
		}
		let flags = SecCSFlags(rawValue: SecCSFlags.RawValue(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))
		var error: Unmanaged<CFError>?
		guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error) == errSecSuccess else {
			let reason = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "invalid signature"
			throw UpdateError("The update is not signed by DisplayMind’s developer (team \(teamID)): \(reason)")
		}
		var information: CFDictionary?
		guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
		      let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, team == teamID else {
			throw UpdateError("The update is not signed by DisplayMind’s developer (team \(teamID)).")
		}
	}

	/// Gatekeeper's own verdict: Developer ID and notarized by Apple.
	static func checkNotarization(of app: URL) throws {
		let result = run("/usr/sbin/spctl", ["--assess", "--type", "execute", "-vv", app.path], timeout: 60)
		guard result.status == 0, result.output.contains("source=Notarized Developer ID") else {
			throw UpdateError("Gatekeeper does not accept the update as notarized: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
		}
	}

	/// Require both the app and its helper, built for the architecture running this updater.
	static func checkArchitectures(of app: URL, expected: MacArchitecture = .current) throws {
		let folder = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		guard !files.isEmpty else { throw UpdateError("The update contains no executable.") }
		for file in files {
			let architectures = machOArchitectures(of: file)
			guard architectures == [expected.rawValue] else {
				throw UpdateError("\(file.lastPathComponent) in the update is \(architectures?.joined(separator: ", ") ?? "not a Mac executable"), expected \(expected.rawValue).")
			}
		}
		let names = Set(files.map(\.lastPathComponent))
		guard names.isSuperset(of: ["DisplayMind", "displayplacer"]) else {
			throw UpdateError("The update is missing DisplayMind or its display helper.")
		}
	}

	/// The architectures of a thin or universal Mach-O file; nil when it is not one.
	static func machOArchitectures(of file: URL) -> [String]? {
		guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
		defer { try? handle.close() }
		guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return nil }
		let bytes = [UInt8](header)
		func little(_ at: Int) -> UInt32 { at + 4 <= bytes.count ? (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) } : 0 }
		func big(_ at: Int) -> UInt32 { at + 4 <= bytes.count ? (0..<4).reduce(0) { $0 << 8 | UInt32(bytes[at + $1]) } : 0 }
		func name(_ type: UInt32, _ subtype: UInt32) -> String {
			switch type {
			case 0x0100_000c: return subtype & 0x00ff_ffff == 2 ? "arm64e" : "arm64"
			case 0x0100_0007: return "x86_64"
			case 7: return "i386"
			case 12: return "arm"
			default: return String(format: "cpu 0x%x", type)
			}
		}
		switch big(0) {
		case 0xcafe_babe, 0xcafe_babf:
			let wide = big(0) == 0xcafe_babf
			let count = Int(big(4))
			guard count > 0, count < 32 else { return nil }
			return (0..<count).map { i in
				let at = 8 + i * (wide ? 32 : 20)
				return name(big(at), big(at + 4))
			}
		default:
			switch little(0) {
			case 0xfeed_facf: return [name(little(4), little(8))]
			case 0xfeed_face: return [name(little(4), little(8)) + " (32-bit)"]
			default: return nil
			}
		}
	}

	// MARK: - Replace

	/// Swaps `staged` into `target` (renamex_np RENAME_SWAP, so the installed path never disappears), runs the
	/// diagnostics and puts the previous copy back when they fail. Returns where the previous copy now is.
	func replace(with staged: URL) throws -> URL {
		let fileManager = FileManager.default
		let previous = target.deletingLastPathComponent().appendingPathComponent(".DisplayMind.app.prev.\(getpid())", isDirectory: true)
		try? fileManager.removeItem(at: previous)
		if fileManager.fileExists(atPath: target.path) {
			if Self.swap(staged, target) {
				try fileManager.moveItem(at: staged, to: previous)
			} else {
				try fileManager.moveItem(at: target, to: previous)
				try fileManager.moveItem(at: staged, to: target)
			}
		} else {
			try fileManager.moveItem(at: staged, to: target)
		}
		do {
			try diagnose(target)
		} catch {
			if fileManager.fileExists(atPath: previous.path) {
				if Self.swap(previous, target) { try? fileManager.removeItem(at: previous) }
				else { try? fileManager.removeItem(at: target); try? fileManager.moveItem(at: previous, to: target) }
			} else {
				try? fileManager.removeItem(at: target)
			}
			throw UpdateError("The new version failed its self-check, so DisplayMind \(installedVersion) was put back. \((error as? UpdateError)?.message ?? error.localizedDescription)")
		}
		return previous
	}

	static func swap(_ a: URL, _ b: URL) -> Bool {
		renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
	}

	static func runDiagnostics(_ app: URL) throws {
		let result = run(app.appendingPathComponent("Contents/MacOS/DisplayMind").path, ["--diagnostics"], timeout: 90)
		guard result.status == 0 else { throw UpdateError(String(result.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(500))) }
	}

	/// After this process exits: drop the previous copy, refresh the Dock's icon cache as tools/install.sh does, and open the new copy.
	static func relaunch(_ target: URL, after pid: Int32, removing previous: URL) throws {
		let script = """
		n=0
		while kill -0 "$1" 2>/dev/null && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
		rm -rf "$2"
		touch "$3"
		/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$3" >/dev/null 2>&1 || true
		/usr/bin/open "$3"
		"""
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", script, "displaymind-relaunch", String(pid), previous.path, target.path]
		process.standardInput = FileHandle.nullDevice
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		try process.run()
	}

	/// A command's exit status and combined output; killed after `timeout` seconds.
	static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: executable)
		process.arguments = arguments
		let pipe = Pipe()
		process.standardOutput = pipe
		process.standardError = pipe
		process.standardInput = FileHandle.nullDevice
		do { try process.run() } catch { return (-1, error.localizedDescription) }
		let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
		timer.schedule(deadline: .now() + timeout)
		timer.setEventHandler { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
		timer.resume()
		defer { timer.cancel() }
		let data = pipe.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		return (process.terminationStatus, String(decoding: data, as: UTF8.self))
	}
}

/// `DisplayMind --install-update`: check the feed and install a newer verified release over this bundle, without
/// relaunching. The same path as the menu's Install and Relaunch, for scripted end-to-end checks against a local feed.
enum UpdateCommand {
	static func run() -> Int32 {
		final class Box: @unchecked Sendable { var status: Int32 = 1 }
		let box = Box()
		let done = DispatchSemaphore(value: 0)
		let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
		Task.detached {
			defer { done.signal() }
			do {
				let feed = UpdateFeed.current()
				let data = try await ReleaseFeed.fetch(feed)
				guard let update = try ReleaseUpdate.available(in: data, installedVersion: installed, feed: feed) else {
					print("DisplayMind \(installed) is up to date.")
					box.status = 0
					return
				}
				let installer = UpdateInstaller.forRunningApp(installedVersion: installed)
				let previous = try await installer.install(update) { print("DisplayMind: \($0.text)") }
				try? FileManager.default.removeItem(at: previous)
				print("DisplayMind: installed \(update.version) over \(installed) at \(installer.target.path)")
				box.status = 0
			} catch FeedError.rateLimited(let until) {
				fputs("DisplayMind: GitHub is limiting update checks until \(until).\n", stderr)
			} catch {
				fputs("DisplayMind: update failed: \((error as? UpdateError)?.message ?? "\(error)")\n", stderr)
			}
		}
		done.wait()
		return box.status
	}
}
