import AppKit
import Combine
import DisplayMindCore

/// Where releases are listed and their assets are downloaded from.
struct UpdateFeed: Equatable {
	/// A JSON list of releases (GitHub's `GET /repos/{repo}/releases` shape).
	let releasesURL: URL
	/// Assets live at `<downloadBase>/<tag>/<name>`.
	let downloadBase: URL
	/// The gh CLI fallback (private repository) applies only to the real feed.
	let githubEndpoint: String?

	static let repository = "chere005/DisplayMind"
	static let github = UpdateFeed(releasesURL: URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=30")!,
	                               downloadBase: URL(string: "https://github.com/\(repository)/releases/download")!,
	                               githubEndpoint: "repos/\(repository)/releases?per_page=30")

	/// `DISPLAYMIND_UPDATE_FEED=http://127.0.0.1:<port>` points a developer check at a local copy of the feed:
	/// `<root>/releases` and `<root>/download/<tag>/<name>`. Only loopback hosts are accepted. Whatever the feed,
	/// an update installs only after its checksum, Developer ID team, bundle id, version, notarization and architecture check out.
	static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> UpdateFeed {
		guard let text = environment["DISPLAYMIND_UPDATE_FEED"], let root = URL(string: text.hasSuffix("/") ? String(text.dropLast()) : text),
		      ["http", "https"].contains(root.scheme ?? ""), ["127.0.0.1", "localhost", "::1"].contains(root.host ?? "") else { return .github }
		return UpdateFeed(releasesURL: root.appendingPathComponent("releases"), downloadBase: root.appendingPathComponent("download"), githubEndpoint: nil)
	}

	func asset(tag: String, name: String) -> URL { downloadBase.appendingPathComponent(tag).appendingPathComponent(name) }
}

enum MacArchitecture: String {
	case arm64, x86_64

	#if arch(x86_64)
	static let current = MacArchitecture.x86_64
	#elseif arch(arm64)
	static let current = MacArchitecture.arm64
	#else
	#error("Unsupported Mac architecture")
	#endif

	// Existing Apple silicon updaters require the original name and a thin arm64 app.
	func diskImageName(version: String) -> String {
		"DisplayMind-\(version)\(self == .x86_64 ? "-intel" : "").dmg"
	}
}

struct ReleaseUpdate: Equatable {
	let version: String
	let tag: String
	/// The notarized disk image and its published `.sha256`.
	let downloadURL: URL
	let checksumURL: URL

	var diskImageName: String { downloadURL.lastPathComponent }

	private struct Release: Decodable {
		struct Asset: Decodable {
			let name: String
			let state: String
			let browserDownloadUrl: URL
		}
		let tagName: String
		let draft: Bool
		let prerelease: Bool
		let assets: [Asset]
	}

	/// The newest published `v<x.y.z>` release, when it is newer than `installedVersion` and carries an uploaded disk image
	/// and checksum at the feed's own URLs. Other tags (`windows-v…`), drafts and prereleases are never offered.
	/// `data` is the feed's release list; a single release object is accepted too.
	static func available(in data: Data, installedVersion: String, feed: UpdateFeed = .github,
	                      architecture: MacArchitecture = .current) throws -> ReleaseUpdate? {
		let decoder = JSONDecoder()
		decoder.keyDecodingStrategy = .convertFromSnakeCase
		let releases: [Release]
		if let list = try? decoder.decode([Release].self, from: data) { releases = list }
		else { releases = [try decoder.decode(Release.self, from: data)] }
		let candidates = releases.compactMap { release -> (version: [Int], release: Release)? in
			guard !release.draft, !release.prerelease, release.tagName.hasPrefix("v"),
			      let version = components(of: String(release.tagName.dropFirst())) else { return nil }
			return (version, release)
		}
		guard let newest = candidates.max(by: { $0.version.lexicographicallyPrecedes($1.version) }),
		      let current = components(of: installedVersion), current.lexicographicallyPrecedes(newest.version) else { return nil }
		let release = newest.release
		let version = String(release.tagName.dropFirst())
		let image = architecture.diskImageName(version: version)
		let url = feed.asset(tag: release.tagName, name: image)
		let checksum = feed.asset(tag: release.tagName, name: image + ".sha256")
		func uploaded(_ name: String, at url: URL) -> Bool {
			release.assets.contains { $0.name == name && $0.state == "uploaded" && $0.browserDownloadUrl == url }
		}
		guard uploaded(image, at: url), uploaded(image + ".sha256", at: checksum) else { return nil }
		return ReleaseUpdate(version: version, tag: release.tagName, downloadURL: url, checksumURL: checksum)
	}

	static func isNewer(_ version: String, than installed: String) -> Bool {
		guard let a = components(of: installed), let b = components(of: version) else { return false }
		return a.lexicographicallyPrecedes(b)
	}

	static func components(of version: String) -> [Int]? {
		let parts = version.split(separator: ".", omittingEmptySubsequences: false)
		let numbers = parts.compactMap { part -> Int? in
			guard let number = Int(part), number >= 0, String(number) == part else { return nil }
			return number
		}
		return parts.count == 3 && numbers.count == 3 ? numbers : nil
	}
}

enum FeedError: Error, Equatable {
	/// GitHub answered 403 (rate limit) or 429; do not ask again before this time.
	case rateLimited(until: Date)
	case unavailable
}

enum ReleaseFeed {
	/// When GitHub asks clients to back off: 429 always, 403 only when the rate limit is spent (or it sends Retry-After).
	/// Retry-After (seconds) wins, then `x-ratelimit-reset` (epoch seconds), else an hour; never more than a day away.
	static func retryDate(status: Int, headers: [String: String], now: Date = Date()) -> Date? {
		let header = { (name: String) in headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value.trimmingCharacters(in: .whitespaces) }
		let retryAfter = header("Retry-After").flatMap(TimeInterval.init)
		guard status == 429 || (status == 403 && (header("x-ratelimit-remaining") == "0" || retryAfter != nil)) else { return nil }
		var date = now.addingTimeInterval(60 * 60)
		if let retryAfter { date = now.addingTimeInterval(max(60, retryAfter)) }
		else if let reset = header("x-ratelimit-reset").flatMap(TimeInterval.init) { date = Date(timeIntervalSince1970: reset).addingTimeInterval(30) }
		return min(max(date, now.addingTimeInterval(60)), now.addingTimeInterval(24 * 60 * 60))
	}

	static func fetch(_ feed: UpdateFeed, session: URLSession = .shared) async throws -> Data {
		var request = URLRequest(url: feed.releasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
		request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
		request.setValue("DisplayMind-updater", forHTTPHeaderField: "User-Agent")
		let (data, response) = try await session.data(for: request)
		let http = response as? HTTPURLResponse
		let status = http?.statusCode ?? 0
		if status == 200 { return data }
		var headers: [String: String] = [:]
		for (key, value) in http?.allHeaderFields ?? [:] { headers["\(key)"] = "\(value)" }
		if let until = retryDate(status: status, headers: headers) { throw FeedError.rateLimited(until: until) }

		// Private releases return 404 unless authenticated. Reuse a local GitHub CLI login when available.
		guard status == 404, let endpoint = feed.githubEndpoint,
		      let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else {
			throw FeedError.unavailable
		}
		let arguments = ["GH_PROMPT_DISABLED=1", "GH_NO_UPDATE_NOTIFIER=1", "DO_NOT_TRACK=1", gh, "api", "--hostname", "github.com", endpoint]
		return try await Task.detached(priority: .utility) {
			let output = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/env"), arguments: arguments, timeout: 15)
			return Data(output.utf8)
		}.value
	}
}

@MainActor final class UpdateChecker: ObservableObject {
	enum Phase: Equatable {
		case idle
		case checking
		case current
		case available(ReleaseUpdate)
		case installing(ReleaseUpdate, UpdateInstaller.Step)
		case relaunching(ReleaseUpdate)
		case failed(String, ReleaseUpdate?)
		case limited(until: Date)
		case unreachable
	}

	@Published private(set) var available: ReleaseUpdate?
	@Published private(set) var phase: Phase = .idle
	var checking: Bool { phase == .checking }
	var busy: Bool { checking || installing }
	/// Installing or relaunching: nothing else may start, not even a check.
	var installing: Bool {
		switch phase {
		case .installing, .relaunching: return true
		default: return false
		}
	}
	let installedVersion: String
	private let notifiedVersionKey = "lastNotifiedUpdateVersion"
	private let notBeforeKey = "updateCheckNotBefore"
	private var timer: Timer?
	private var answered: Date?
	private let feed: UpdateFeed
	private let defaults: UserDefaults
	private var window: UpdateWindow?
	/// A manual request arrived while a quiet check was running: that check shows its result in the window.
	private var manualWaiting = false
	/// Reads the release list; tests substitute a fixture.
	var fetch: (UpdateFeed) async throws -> Data = { try await ReleaseFeed.fetch($0) }
	/// Whether the update window is on screen; tests substitute their own answer.
	var isPresenting: (() -> Bool)?
	private var presenting: Bool { isPresenting?() ?? window?.isVisible ?? false }

	init(installedVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
	     feed: UpdateFeed = .current(), defaults: UserDefaults = .standard) {
		self.installedVersion = installedVersion
		self.feed = feed
		self.defaults = defaults
	}

	/// Preview only: show a phase without checking anything.
	init(previewPhase: Phase, installedVersion: String) {
		self.installedVersion = installedVersion
		self.feed = .github
		self.defaults = UserDefaults(suiteName: "DisplayMind-preview") ?? .standard
		self.phase = previewPhase
	}

	/// Quietly at launch and once a day: a newer release posts one notification per version; failures say nothing.
	func start() {
		Task { await check() }
		// Timers stop while the Mac sleeps, so a short one asks the clock whether the daily check is due.
		timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
			Task { @MainActor in await self?.checkIfDue() }
		}
		timer?.tolerance = 60
	}

	/// The daily check: due a day after the last one that got an answer, so one that failed is tried again at the next step.
	func checkIfDue(now: Date = Date()) async {
		if let answered, abs(now.timeIntervalSince(answered)) < 24 * 60 * 60 { return }
		await check()
	}

	deinit { timer?.invalidate() }

	/// "Check for Updates…": shows the update window with the result.
	func checkFromMenu() {
		// The phase is set before the window appears, so it never opens on a stale or idle state.
		let fetching = begin(manual: true)
		showWindow()
		if fetching { Task { await finish() } }
	}

	/// The menu's "Install DisplayMind x.y.z…": shows the offer, which installs only when confirmed.
	func showAvailable() {
		guard let available else { return checkFromMenu() }
		if !busy { phase = .available(available) }
		else if checking { manualWaiting = true }
		showWindow()
	}

	/// A manual check reports every outcome in the update window. A quiet one (launch, daily) changes nothing on screen
	/// unless it finds an update, and is skipped while the window shows a result. A manual request made while a check
	/// is already running takes over that check's result instead of being dropped.
	func check(manual: Bool = false) async {
		if begin(manual: manual) { await finish() }
	}

	/// Starts a check; false when there is nothing to fetch (one is running, an install is under way, or GitHub asked us to wait).
	private func begin(manual: Bool) -> Bool {
		if checking { manualWaiting = manualWaiting || manual; return false }
		guard !installing, manual || !presenting else { return false }
		if let notBefore = defaults.object(forKey: notBeforeKey) as? Date, notBefore > Date() {
			if manual { phase = .limited(until: notBefore) }
			return false
		}
		manualWaiting = manual
		phase = .checking
		return true
	}

	private func finish() async {
		let outcome: Result<ReleaseUpdate?, Error>
		do {
			let data = try await fetch(feed)
			outcome = .success(try ReleaseUpdate.available(in: data, installedVersion: installedVersion, feed: feed))
		} catch {
			outcome = .failure(error)
		}
		let shown = manualWaiting || presenting
		manualWaiting = false
		if case .success = outcome { answered = Date() }
		switch outcome {
		case .success(let update?):
			available = update
			phase = .available(update)
			if !shown && defaults.string(forKey: notifiedVersionKey) != update.version {
				Notifier.live.post("DisplayMind \(update.version) is available", "Choose Install DisplayMind \(update.version) in the DisplayMind menu.")
			}
			defaults.set(update.version, forKey: notifiedVersionKey)
		case .success(nil):
			available = nil
			phase = shown ? .current : .idle
		case .failure(FeedError.rateLimited(let until)):
			defaults.set(until, forKey: notBeforeKey)
			phase = shown ? .limited(until: until) : .idle
		case .failure:
			phase = shown ? .unreachable : .idle
		}
	}

	/// Download, verify and replace this copy, then quit; a helper reopens the new copy once this process has exited.
	func install() {
		guard case .available(let update) = phase else { return }
		let installer = UpdateInstaller.forRunningApp(installedVersion: installedVersion)
		phase = .installing(update, .downloading)
		Task {
			do {
				let previous = try await installer.install(update) { step in
					Task { @MainActor [weak self] in
						if case .installing = self?.phase { self?.phase = .installing(update, step) }
					}
				}
				phase = .relaunching(update)
				do {
					try UpdateInstaller.relaunch(installer.target, after: ProcessInfo.processInfo.processIdentifier, removing: previous)
				} catch {
					// The new copy is already in place; without the helper, quitting is all that is left to do.
					try? FileManager.default.removeItem(at: previous)
				}
				NSApplication.shared.terminate(nil)
			} catch {
				phase = .failed((error as? UpdateError)?.message ?? error.localizedDescription, update)
			}
		}
	}

	func dismiss() {
		manualWaiting = false
		if !busy { phase = available.map(Phase.available) ?? .idle }
		window?.close()
	}

	func openInBrowser(_ update: ReleaseUpdate) {
		NSWorkspace.shared.open(update.downloadURL)
		dismiss()
	}

	private func showWindow() {
		if window == nil { window = UpdateWindow(checker: self) }
		window?.show()
	}
}
