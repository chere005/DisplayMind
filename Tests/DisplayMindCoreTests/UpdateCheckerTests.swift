import XCTest
@testable import DisplayMind

final class UpdateCheckerTests: XCTestCase {
	private func asset(_ tag: String, _ name: String, state: String = "uploaded", url: String? = nil) -> [String: Any] {
		["name": name, "state": state, "browser_download_url": url ?? "https://github.com/chere005/DisplayMind/releases/download/\(tag)/\(name)"]
	}

	private func releaseObject(tag: String = "v0.20.0", image: String? = nil, checksum: Bool = true, downloadURL: String? = nil,
	                           state: String = "uploaded", draft: Bool = false, prerelease: Bool = false) -> [String: Any] {
		let name = image ?? MacArchitecture.current.diskImageName(version: String(tag.dropFirst()))
		var assets = [asset(tag, name, state: state, url: downloadURL)]
		if checksum { assets.append(asset(tag, name + ".sha256")) }
		return ["tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets]
	}

	private func release(tag: String = "v0.20.0", image: String? = nil, checksum: Bool = true, downloadURL: String? = nil,
	                     state: String = "uploaded", draft: Bool = false, prerelease: Bool = false) throws -> Data {
		try JSONSerialization.data(withJSONObject: releaseObject(tag: tag, image: image, checksum: checksum, downloadURL: downloadURL,
		                                                         state: state, draft: draft, prerelease: prerelease))
	}

	func testNumericVersionOrderingAndTrustedDownload() throws {
		let data = try release()
		let update = try XCTUnwrap(ReleaseUpdate.available(in: data, installedVersion: "0.9.0"))
		XCTAssertEqual(update.version, "0.20.0")
		let name = MacArchitecture.current.diskImageName(version: update.version)
		XCTAssertEqual(update.downloadURL.absoluteString, "https://github.com/chere005/DisplayMind/releases/download/v0.20.0/\(name)")
		XCTAssertEqual(update.checksumURL.absoluteString, "https://github.com/chere005/DisplayMind/releases/download/v0.20.0/\(name).sha256")
		XCTAssertNil(try ReleaseUpdate.available(in: data, installedVersion: "0.20.0"))
		XCTAssertNil(try ReleaseUpdate.available(in: data, installedVersion: "0.21.0"))
	}

	func testMatchingDiskImageAndChecksumAreRequiredForEachMac() throws {
		let tag = "v2.1.0"
		let arm = "DisplayMind-2.1.0.dmg"
		let intel = "DisplayMind-2.1.0-intel.dmg"
		var both = releaseObject(tag: tag)
		both["assets"] = [arm, intel].flatMap { [asset(tag, $0), asset(tag, $0 + ".sha256")] }
		let data = try JSONSerialization.data(withJSONObject: both)
		for (architecture, image, other) in [(MacArchitecture.arm64, arm, intel), (.x86_64, intel, arm)] {
			let update = try XCTUnwrap(ReleaseUpdate.available(in: data, installedVersion: "2.0.0", architecture: architecture))
			XCTAssertEqual(update.diskImageName, image)
			XCTAssertEqual(update.downloadURL.lastPathComponent, image)
			XCTAssertEqual(update.checksumURL.lastPathComponent, image + ".sha256")
			let wrong = try release(tag: tag, image: other)
			XCTAssertNil(try ReleaseUpdate.available(in: wrong, installedVersion: "2.0.0", architecture: architecture))
			var partial = both
			partial["assets"] = [asset(tag, image), asset(tag, other), asset(tag, other + ".sha256")]
			let missing = try JSONSerialization.data(withJSONObject: partial)
			XCTAssertNil(try ReleaseUpdate.available(in: missing, installedVersion: "2.0.0", architecture: architecture))
		}
	}

	func testOnlyPublishedReleasesWithUploadedInstallerAndChecksumQualify() throws {
		for data in try [release(image: "DisplayMind-0.20.0-unnotarized.dmg"), release(checksum: false),
		                 release(state: "new"), release(draft: true), release(prerelease: true),
		                 release(tag: "v0.20.0-beta"), release(tag: "v0.020.0")] {
			XCTAssertNil(try ReleaseUpdate.available(in: data, installedVersion: "0.19.0"))
		}
	}

	func testRejectsAnInstallerOutsideTheExpectedRepositoryAndTag() throws {
		for url in ["https://downloads.example/DisplayMind-0.20.0.dmg",
		            "https://github.com/another/DisplayMind/releases/download/v0.20.0/DisplayMind-0.20.0.dmg",
		            "https://github.com/chere005/DisplayMind/releases/download/v0.21.0/DisplayMind-0.20.0.dmg"] {
			XCTAssertNil(try ReleaseUpdate.available(in: release(downloadURL: url), installedVersion: "0.19.0"))
		}
	}

	func testTheListOffersTheNewestMacReleaseAndIgnoresWindowsTags() throws {
		let list: [[String: Any]] = [
			["tag_name": "windows-v3.0.0", "draft": false, "prerelease": false,
			 "assets": [asset("windows-v3.0.0", "DisplayMind-3.0.0.dmg"), asset("windows-v3.0.0", "DisplayMind-3.0.0.dmg.sha256")]],
			releaseObject(tag: "v1.0.0"), releaseObject(tag: "v1.2.0"), releaseObject(tag: "v1.10.0", draft: true), releaseObject(tag: "v0.22.0")]
		let data = try JSONSerialization.data(withJSONObject: list)
		XCTAssertEqual(try ReleaseUpdate.available(in: data, installedVersion: "1.0.0")?.version, "1.2.0")
		XCTAssertNil(try ReleaseUpdate.available(in: data, installedVersion: "1.2.0"))

		// The newest release without its checksum yet is not replaced by an older one.
		let incomplete = try JSONSerialization.data(withJSONObject: [releaseObject(tag: "v1.3.0", checksum: false), releaseObject(tag: "v1.2.0")])
		XCTAssertNil(try ReleaseUpdate.available(in: incomplete, installedVersion: "1.0.0"))
	}

	func testALocalFeedIsAcceptedOnlyOnLoopback() {
		let local = UpdateFeed.current(environment: ["DISPLAYMIND_UPDATE_FEED": "http://127.0.0.1:18100/"])
		XCTAssertEqual(local.releasesURL.absoluteString, "http://127.0.0.1:18100/releases")
		XCTAssertEqual(local.asset(tag: "v1.1.0", name: "DisplayMind-1.1.0.dmg").absoluteString, "http://127.0.0.1:18100/download/v1.1.0/DisplayMind-1.1.0.dmg")
		XCTAssertNil(local.githubEndpoint)
		for value in ["https://example.com/feed", "file:///tmp/feed", "http://10.0.0.2:18100", ""] {
			XCTAssertEqual(UpdateFeed.current(environment: ["DISPLAYMIND_UPDATE_FEED": value]), .github, value)
		}
		XCTAssertEqual(UpdateFeed.current(environment: [:]), .github)
	}

	func testGitHubRateLimitsBackOff() {
		let now = Date(timeIntervalSince1970: 1_000_000)
		XCTAssertEqual(ReleaseFeed.retryDate(status: 429, headers: ["Retry-After": "120"], now: now), now.addingTimeInterval(120))
		XCTAssertEqual(ReleaseFeed.retryDate(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1000600"], now: now),
		               Date(timeIntervalSince1970: 1_000_630))
		XCTAssertEqual(ReleaseFeed.retryDate(status: 429, headers: [:], now: now), now.addingTimeInterval(3600))
		XCTAssertEqual(ReleaseFeed.retryDate(status: 429, headers: ["retry-after": "999999"], now: now), now.addingTimeInterval(86400))
		XCTAssertEqual(ReleaseFeed.retryDate(status: 429, headers: ["Retry-After": "1"], now: now), now.addingTimeInterval(60))
		// A 403 that is not a rate limit (forbidden, abuse page without headers) is an ordinary failure.
		XCTAssertNil(ReleaseFeed.retryDate(status: 403, headers: ["x-ratelimit-remaining": "12"], now: now))
		XCTAssertNil(ReleaseFeed.retryDate(status: 404, headers: [:], now: now))
		XCTAssertNil(ReleaseFeed.retryDate(status: 200, headers: ["Retry-After": "5"], now: now))
	}

	func testFeedResponsesFromAFixtureServer() async throws {
		let feed = UpdateFeed.current(environment: ["DISPLAYMIND_UPDATE_FEED": "http://127.0.0.1:18100"])
		let list = try localList("1.1.0")
		let session = FixtureServer.session(["/releases": .init(status: 200, body: list)])
		let data = try await ReleaseFeed.fetch(feed, session: session)
		XCTAssertEqual(try ReleaseUpdate.available(in: data, installedVersion: "1.0.0", feed: feed)?.version, "1.1.0")

		let limited = FixtureServer.session(["/releases": .init(status: 403, body: Data("rate limited".utf8), headers: ["x-ratelimit-remaining": "0", "retry-after": "300"])])
		do { _ = try await ReleaseFeed.fetch(feed, session: limited); XCTFail("expected a rate limit") }
		catch FeedError.rateLimited(let until) { XCTAssertGreaterThan(until, Date().addingTimeInterval(200)) }

		let tooMany = FixtureServer.session(["/releases": .init(status: 429, body: Data())])
		do { _ = try await ReleaseFeed.fetch(feed, session: tooMany); XCTFail("expected a rate limit") }
		catch FeedError.rateLimited {}

		// A local feed never falls back to the gh CLI.
		let missing = FixtureServer.session([:])
		do { _ = try await ReleaseFeed.fetch(feed, session: missing); XCTFail("expected a failure") }
		catch { XCTAssertEqual(error as? FeedError, .unavailable) }
	}

	private func localList(_ version: String) throws -> Data {
		let name = MacArchitecture.current.diskImageName(version: version)
		let base = "http://127.0.0.1:18100/download/v\(version)/\(name)"
		return try JSONSerialization.data(withJSONObject: [[
			"tag_name": "v\(version)", "draft": false, "prerelease": false,
			"assets": [["name": name, "state": "uploaded", "browser_download_url": base],
			           ["name": name + ".sha256", "state": "uploaded", "browser_download_url": base + ".sha256"]]]])
	}

	@MainActor private func checker(presenting: Bool = false) -> UpdateChecker {
		let checker = UpdateChecker(installedVersion: "1.0.0", feed: .current(environment: ["DISPLAYMIND_UPDATE_FEED": "http://127.0.0.1:18100"]),
		                            defaults: UserDefaults(suiteName: "DisplayMind-tests-\(UUID().uuidString)")!)
		checker.isPresenting = { presenting }
		return checker
	}

	/// Choosing Check for Updates… while the quiet launch or daily check is still running shows that check's outcome,
	/// never a window stuck on "Checking for Updates…".
	@MainActor func testAManualCheckDuringAQuietCheckShowsItsOutcome() async throws {
		let until = Date().addingTimeInterval(600)
		let cases: [(Result<Data, Error>, UpdateChecker.Phase)] = [
			(.success(try localList("1.0.0")), .current),
			(.failure(FeedError.unavailable), .unreachable),
			(.failure(URLError(.timedOut)), .unreachable),
			(.failure(FeedError.rateLimited(until: until)), .limited(until: until))]
		for (outcome, expected) in cases {
			let checker = checker()
			let gate = FetchGate()
			var fetches = 0
			checker.fetch = { _ in fetches += 1; return try await gate.wait() }
			let quiet = Task { await checker.check() }
			while !gate.waiting { await Task.yield() }
			XCTAssertEqual(checker.phase, .checking)
			await checker.check(manual: true)
			XCTAssertEqual(checker.phase, .checking, "the manual request joins the running check")
			gate.open(outcome)
			await quiet.value
			XCTAssertEqual(checker.phase, expected)
			XCTAssertEqual(fetches, 1)
		}

		// The same when the window is opened from the Install item while a check is running.
		let checker = checker()
		let gate = FetchGate()
		checker.fetch = { _ in try await gate.wait() }
		let quiet = Task { await checker.check() }
		while !gate.waiting { await Task.yield() }
		await checker.check(manual: true)
		gate.open(.success(try localList("1.1.0")))
		await quiet.value
		XCTAssertEqual(checker.phase, .available(try XCTUnwrap(checker.available)))
		XCTAssertEqual(checker.available?.version, "1.1.0")
	}

	@MainActor func testAQuietCheckSaysNothingUnlessItFindsAnUpdate() async throws {
		for outcome: Result<Data, Error> in [.success(try localList("1.0.0")), .failure(FeedError.unavailable)] {
			let checker = checker()
			checker.fetch = { _ in try outcome.get() }
			await checker.check()
			XCTAssertEqual(checker.phase, .idle)
		}
		let manual = checker()
		manual.fetch = { _ in try self.localList("1.0.0") }
		await manual.check(manual: true)
		XCTAssertEqual(manual.phase, .current)
	}

	/// Timers stop while the Mac sleeps, so the daily check goes by the clock; one that failed is tried again.
	@MainActor func testTheDailyCheckGoesByTheClock() async throws {
		let checker = checker()
		var fetches = 0
		checker.fetch = { _ in fetches += 1; throw FeedError.unavailable }
		await checker.checkIfDue()
		await checker.checkIfDue()
		XCTAssertEqual(fetches, 2)
		checker.fetch = { _ in fetches += 1; return try self.localList("1.0.0") }
		await checker.checkIfDue()
		await checker.checkIfDue()
		await checker.checkIfDue(now: Date().addingTimeInterval(24 * 60 * 60 - 60))
		XCTAssertEqual(fetches, 3)
		await checker.checkIfDue(now: Date().addingTimeInterval(24 * 60 * 60 + 60))
		XCTAssertEqual(fetches, 4)
	}

	/// The daily check never replaces a result on screen with "Checking for Updates…".
	@MainActor func testAQuietCheckLeavesAResultOnScreenAlone() async throws {
		let checker = checker(presenting: true)
		var fetches = 0
		checker.fetch = { _ in fetches += 1; throw FeedError.unavailable }
		await checker.check(manual: true)
		XCTAssertEqual(checker.phase, .unreachable)
		await checker.check()
		XCTAssertEqual(checker.phase, .unreachable)
		XCTAssertEqual(fetches, 1)
	}
}

/// Serves fixture responses by URL path through URLProtocol: no sockets, no network.
final class FixtureServer: URLProtocol {
	struct Response { var status: Int; var body: Data; var headers: [String: String] = [:] }
	private static let lock = NSLock()
	private static var routes: [String: [String: Response]] = [:]

	static func session(_ responses: [String: Response]) -> URLSession {
		let id = UUID().uuidString
		lock.lock(); routes[id] = responses; lock.unlock()
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [FixtureServer.self]
		configuration.httpAdditionalHeaders = ["X-Fixture": id]
		return URLSession(configuration: configuration)
	}

	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		let id = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
		Self.lock.lock(); let response = Self.routes[id]?[request.url?.path ?? ""]; Self.lock.unlock()
		let answer = response ?? Response(status: 404, body: Data("not found".utf8))
		let http = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
		client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: answer.body)
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}
}

/// Holds a fixture fetch open until the test decides its outcome.
@MainActor final class FetchGate {
	private var continuation: CheckedContinuation<Data, Error>?
	var waiting: Bool { continuation != nil }

	func wait() async throws -> Data { try await withCheckedThrowingContinuation { continuation = $0 } }

	func open(_ outcome: Result<Data, Error>) {
		continuation?.resume(with: outcome)
		continuation = nil
	}
}
