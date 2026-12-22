#pragma once
#include "windows.hpp"
#include "guards.hpp"
#include "version.h"
#include <atomic>
#include <mutex>
#include <optional>

namespace dm {
// The Windows updater mirrors the macOS one: the feed is GitHub's release list, only `windows-v<x.y.z>` tags are ever
// offered, the setup program is downloaded with its published .sha256, both are verified, and the setup then replaces
// the installed copy silently. Nothing here touches displays, audio, Cast or the login registration.
struct UpdateError : std::runtime_error { using std::runtime_error::runtime_error; };
struct RateLimited : std::runtime_error {
	int64_t until;
	RateLimited(int64_t when) : std::runtime_error("GitHub asked clients to wait."), until(when) {}
};
struct FeedUnavailable : std::runtime_error { using std::runtime_error::runtime_error; };

struct UpdateFeed {
	static constexpr const char* repository = "chere005/DisplayMind";
	std::wstring releasesUrl, downloadBase;
	bool paged = true; // only GitHub's own list is paged; a local fixture feed is one document
	static UpdateFeed github();
	// DISPLAYMIND_UPDATE_FEED=http://127.0.0.1:<port>: `<root>/releases` and `<root>/download/<tag>/<name>`; loopback hosts only.
	static UpdateFeed fromEnvironment(const std::wstring& value);
	static UpdateFeed current();
	std::wstring asset(const std::string& tag, const std::string& name) const;
};
struct ReleaseUpdate {
	std::string version, tag, notes;
	std::wstring downloadUrl, checksumUrl;
	std::string setupName() const { return "DisplayMind-Setup-" + version + "-x64.exe"; }
	// Both offscreen previews offer the next minor, including on fixture builds.
	static ReleaseUpdate preview() {
		ReleaseUpdate offer;
		offer.version = std::to_string(DM_MAJOR) + "." + std::to_string(DM_MINOR + 1) + ".0";
		offer.tag = "windows-v" + offer.version;
		return offer;
	}
	bool operator==(const ReleaseUpdate&) const = default;
};
struct ReleaseScan {
	std::optional<ReleaseUpdate> update;
	bool sawWindowsRelease = false;
	size_t releases = 0;
};
std::optional<std::vector<int>> versionComponents(const std::string& version);
bool isNewerVersion(const std::string& version, const std::string& installed);
// `data` is a release list (or a single release object). Drafts, prereleases and macOS `v<x.y.z>` tags are never offered.
ReleaseScan scanReleases(const std::string& data, const std::string& installed, const UpdateFeed& feed);
std::string plainNotes(const std::string& markdown, size_t limit = 1800);
// GitHub asks clients to back off with 429, or 403 once the limit is spent (or Retry-After is sent). Header names are lower case.
std::optional<int64_t> retryAfter(int status, const std::map<std::string, std::string>& headers, int64_t nowMs);
std::string sha256File(const fs::path& file);
std::string sha256Text(const std::string& text);
void checkChecksum(const fs::path& file, const std::string& published, const std::string& name);
std::string fileProductVersion(const fs::path& file);
std::string releaseDataFromHttp(const UpdateFeed& feed, int page);

struct HttpResponse { int status = 0; std::map<std::string, std::string> headers; std::string body; };
using HttpProgress = std::function<void(uint64_t received, uint64_t total)>;
// WinHTTP; https everywhere except loopback http for the test feed. A file target receives the body (limit bytes at most).
HttpResponse httpGet(const std::wstring& url, size_t limit, const std::wstring& accept = L"", const fs::path& toFile = {}, const HttpProgress& progress = {});

enum class UpdatePhase { idle, checking, current, available, installing, relaunching, failed, limited, unreachable };
enum class InstallStep { downloading, verifying, replacing };
struct UpdateState {
	UpdatePhase phase = UpdatePhase::idle;
	std::optional<ReleaseUpdate> update;    // the offer (available / installing / failed)
	std::optional<ReleaseUpdate> available; // the newest known update, whatever the window shows
	InstallStep step = InstallStep::downloading;
	double progress = -1;                   // 0..1 while downloading, -1 when unknown
	std::string message;
	int64_t until = 0;
};
struct UpdateConfig {
	std::string installedVersion = DM_VERSION_STRING;
	UpdateFeed feed = UpdateFeed::current();
	fs::path dataFolder;
	fs::path installDirectory;               // where the setup program puts the app; the running copy must be there
	fs::path runningExecutable;
	std::vector<std::wstring> setupArguments; // test-only redirect (/TESTROOT=...)
	std::function<std::string(const UpdateFeed&, int)> fetch = releaseDataFromHttp;
	std::function<void()> changed;
	std::function<void(const ReleaseUpdate&)> announce; // a quiet check found a version it has not announced yet
	std::function<void()> quit;                         // the setup program started; leave
	std::function<void(const fs::path&, const std::vector<std::wstring>&)> launch;
	std::function<int64_t()> now = utcMillis;
	std::function<void(const std::string&)> log;
};
fs::path standardInstallDirectory();
class UpdateChecker {
	UpdateConfig config;
	mutable std::mutex mutex;
	UpdateState current;
	bool manualWaiting = false;
	std::atomic<bool> presenting{false};
	int64_t notBefore = 0;
	std::atomic<int64_t> answered{0};       // the last check that got an answer
	std::string notified;
	void publish(const std::function<void(UpdateState&)>& change);
	bool begin(bool manual);
	void finish();
	void saveState();
	void checkTarget() const;
public:
	explicit UpdateChecker(UpdateConfig settings);
	// Blocking: call from a worker thread. A quiet check (launch, daily) says nothing unless it finds an update and is skipped
	// while the window shows a result; a manual one reports every outcome and joins a check already running.
	void check(bool manual);
	// The daily check goes by the clock: window timers stop while the computer sleeps. One that failed stays due.
	bool due() const;
	void install();
	void showAvailable();
	void dismiss();
	void setPresenting(bool visible) { presenting = visible; }
	UpdateState state() const { std::lock_guard<std::mutex> lock(mutex); return current; }
	bool busy() const { auto s = state(); return s.phase == UpdatePhase::checking || s.phase == UpdatePhase::installing || s.phase == UpdatePhase::relaunching; }
	const UpdateConfig& configuration() const { return config; }
};
}
namespace dm {
// Headless end-to-end path (`--install-update <result.json>`): check the feed, install the offered release through the
// setup program and report the outcome as JSON. Exit code 0 means installing or already current.
int runInstallUpdate(const fs::path& dataFolder, const fs::path& resultFile);
}
