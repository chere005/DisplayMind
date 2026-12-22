#include "update.hpp"
#include <winhttp.h>
#include <winver.h>
#include <bcrypt.h>
#include <algorithm>
#include <cctype>
#include <cwctype>
#include <fstream>
#include <random>

namespace dm {
namespace {
bool loopbackHost(std::wstring host) {
	std::transform(host.begin(), host.end(), host.begin(), [](wchar_t c) { return wchar_t(std::towlower(c)); });
	return host == L"127.0.0.1" || host == L"localhost" || host == L"::1" || host == L"[::1]";
}
std::string lower(std::string text) { for (auto& c : text) c = char(std::tolower(static_cast<unsigned char>(c))); return text; }
struct Handle {
	HINTERNET value = nullptr;
	Handle() = default;
	explicit Handle(HINTERNET h) : value(h) {}
	Handle(const Handle&) = delete;
	Handle& operator=(const Handle&) = delete;
	~Handle() { if (value) WinHttpCloseHandle(value); }
	explicit operator bool() const { return value != nullptr; }
};
std::string temporaryName() { return newId().substr(0, 12); }
}

UpdateFeed UpdateFeed::github() {
	return {L"https://api.github.com/repos/" + wide(repository) + L"/releases?per_page=100", L"https://github.com/" + wide(repository) + L"/releases/download", true};
}
UpdateFeed UpdateFeed::fromEnvironment(const std::wstring& value) {
	if (value.empty()) return github();
	URL_COMPONENTSW parts{sizeof(parts)};
	wchar_t host[256]{};
	parts.lpszHostName = host; parts.dwHostNameLength = 256; parts.dwSchemeLength = static_cast<DWORD>(-1);
	if (!WinHttpCrackUrl(value.c_str(), 0, 0, &parts)) return github();
	if ((parts.nScheme != INTERNET_SCHEME_HTTP && parts.nScheme != INTERNET_SCHEME_HTTPS) || !loopbackHost(host)) return github();
	std::wstring root = value;
	while (!root.empty() && root.back() == L'/') root.pop_back();
	return {root + L"/releases", root + L"/download", false};
}
UpdateFeed UpdateFeed::current() {
	wchar_t buffer[2048]{};
	auto length = GetEnvironmentVariableW(L"DISPLAYMIND_UPDATE_FEED", buffer, 2048);
	return length && length < 2048 ? fromEnvironment(buffer) : github();
}
std::wstring UpdateFeed::asset(const std::string& tag, const std::string& name) const { return downloadBase + L"/" + wide(tag) + L"/" + wide(name); }

std::optional<std::vector<int>> versionComponents(const std::string& version) {
	std::vector<int> numbers;
	size_t start = 0;
	for (;;) {
		auto end = version.find('.', start);
		auto part = version.substr(start, end == std::string::npos ? end : end - start);
		if (part.empty() || part.size() > 6 || !std::all_of(part.begin(), part.end(), [](char c) { return c >= '0' && c <= '9'; }) || (part.size() > 1 && part[0] == '0')) return std::nullopt;
		numbers.push_back(std::stoi(part));
		if (end == std::string::npos) break;
		start = end + 1;
	}
	if (numbers.size() != 3) return std::nullopt;
	return numbers;
}
bool isNewerVersion(const std::string& version, const std::string& installed) {
	auto a = versionComponents(installed), b = versionComponents(version);
	return a && b && std::lexicographical_compare(a->begin(), a->end(), b->begin(), b->end());
}
static std::string optionalString(const Json& object, const std::string& key) {
	if (!object.has(key) || object.at(key).null()) return {};
	return object.at(key).string();
}
ReleaseScan scanReleases(const std::string& data, const std::string& installed, const UpdateFeed& feed) {
	auto parsed = Json::parse(data);
	std::vector<Json> list;
	if (std::holds_alternative<Json::Array>(parsed.value)) list = parsed.array();
	else list.push_back(parsed);
	ReleaseScan scan;
	scan.releases = list.size();
	struct Candidate { std::vector<int> version; const Json* release; };
	std::vector<Candidate> candidates;
	for (const auto& release : list) {
		try {
			if (!std::holds_alternative<Json::Object>(release.value)) continue;
			auto tag = release.at("tag_name").string();
			if (tag.rfind("windows-v", 0) != 0) continue;
			scan.sawWindowsRelease = true;
			if (release.flag("draft") || release.flag("prerelease")) continue;
			auto version = versionComponents(tag.substr(9));
			if (version) candidates.push_back({*version, &release});
		} catch (const std::exception&) {}
	}
	if (candidates.empty()) return scan;
	auto newest = std::max_element(candidates.begin(), candidates.end(), [](const Candidate& a, const Candidate& b) { return a.version < b.version; });
	auto tag = newest->release->at("tag_name").string(), version = tag.substr(9);
	if (!isNewerVersion(version, installed)) return scan;
	ReleaseUpdate update;
	update.version = version; update.tag = tag;
	auto setup = update.setupName();
	update.downloadUrl = feed.asset(tag, setup);
	update.checksumUrl = feed.asset(tag, setup + ".sha256");
	auto uploaded = [&](const std::string& name, const std::wstring& url) {
		if (!newest->release->has("assets")) return false;
		for (const auto& asset : newest->release->at("assets").array()) {
			try {
				if (asset.at("name").string() == name && asset.at("state").string() == "uploaded" && wide(asset.at("browser_download_url").string()) == url) return true;
			} catch (const std::exception&) {}
		}
		return false;
	};
	if (!uploaded(setup, update.downloadUrl) || !uploaded(setup + ".sha256", update.checksumUrl)) return scan;
	update.notes = plainNotes(optionalString(*newest->release, "body"));
	scan.update = std::move(update);
	return scan;
}
std::string plainNotes(const std::string& markdown, size_t limit) {
	std::string out, line;
	auto flush = [&] {
		size_t start = 0;
		while (start < line.size() && line[start] == '#') ++start;
		if (start && start < line.size() && line[start] == ' ') line.erase(0, start + 1);
		if (line.rfind("- ", 0) == 0 || line.rfind("* ", 0) == 0) line = "\xE2\x80\xA2 " + line.substr(2);
		for (size_t at; (at = line.find("**")) != std::string::npos;) line.erase(at, 2);
		for (size_t at; (at = line.find('`')) != std::string::npos;) line.erase(at, 1);
		out += line + "\n"; line.clear();
	};
	for (char c : markdown) { if (c == '\n') flush(); else if (c != '\r') line += c; }
	if (!line.empty()) flush();
	while (!out.empty() && out.back() == '\n') out.pop_back();
	if (out.size() > limit) {
		out.resize(limit);
		while (!out.empty() && (static_cast<unsigned char>(out.back()) & 0xC0) == 0x80) out.pop_back(); // never cut a UTF-8 sequence
		if (!out.empty() && static_cast<unsigned char>(out.back()) >= 0xC0) out.pop_back();
		out += "\xE2\x80\xA6";
	}
	return out;
}
std::optional<int64_t> retryAfter(int status, const std::map<std::string, std::string>& headers, int64_t nowMs) {
	auto header = [&](const std::string& name) -> std::optional<std::string> {
		auto found = headers.find(name);
		if (found == headers.end()) return std::nullopt;
		return trim(found->second);
	};
	auto number = [](const std::optional<std::string>& text) -> std::optional<int64_t> {
		if (!text || text->empty() || text->size() > 12 || !std::all_of(text->begin(), text->end(), [](char c) { return c >= '0' && c <= '9'; })) return std::nullopt;
		return std::stoll(*text);
	};
	auto wait = number(header("retry-after"));
	auto remaining = header("x-ratelimit-remaining");
	if (!(status == 429 || (status == 403 && ((remaining && *remaining == "0") || wait)))) return std::nullopt;
	int64_t date = nowMs + 60LL * 60 * 1000;
	if (wait) date = nowMs + std::max<int64_t>(60, *wait) * 1000;
	else if (auto reset = number(header("x-ratelimit-reset"))) date = (*reset + 30) * 1000;
	return std::min(std::max(date, nowMs + 60 * 1000), nowMs + 24LL * 60 * 60 * 1000);
}

struct Hash {
	BCRYPT_ALG_HANDLE algorithm = nullptr;
	BCRYPT_HASH_HANDLE hash = nullptr;
	Hash() {
		if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0 || BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) < 0) throw std::runtime_error("SHA-256 is unavailable");
	}
	~Hash() { if (hash) BCryptDestroyHash(hash); if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0); }
	void add(const void* data, size_t size) { if (BCryptHashData(hash, static_cast<PUCHAR>(const_cast<void*>(data)), static_cast<ULONG>(size), 0) < 0) throw std::runtime_error("SHA-256 failed"); }
	std::string finish() {
		UCHAR digest[32]{};
		if (BCryptFinishHash(hash, digest, sizeof(digest), 0) < 0) throw std::runtime_error("SHA-256 failed");
		static const char* digits = "0123456789abcdef";
		std::string out;
		for (auto b : digest) { out += digits[b >> 4]; out += digits[b & 15]; }
		return out;
	}
};
std::string sha256Text(const std::string& text) { Hash h; h.add(text.data(), text.size()); return h.finish(); }
std::string sha256File(const fs::path& file) {
	std::ifstream in(file, std::ios::binary);
	if (!in) throw std::runtime_error("Cannot read " + narrow(file.wstring()));
	Hash h;
	std::vector<char> buffer(1 << 16);
	while (in.read(buffer.data(), buffer.size()) || in.gcount()) h.add(buffer.data(), static_cast<size_t>(in.gcount()));
	return h.finish();
}
// `<64 hex digits>  DisplayMind-Setup-x.y.z-x64.exe`, as tools/dtp.ps1 writes it.
void checkChecksum(const fs::path& file, const std::string& published, const std::string& name) {
	std::vector<std::string> fields;
	std::string word;
	for (char c : published + " ") { if (std::isspace(static_cast<unsigned char>(c))) { if (!word.empty()) fields.push_back(word); word.clear(); } else word += c; }
	if (fields.size() != 2 || fields[0].size() != 64 || !std::all_of(fields[0].begin(), fields[0].end(), [](char c) { return std::isxdigit(static_cast<unsigned char>(c)) != 0; }) || (fields[1] != name && fields[1] != "*" + name))
		throw UpdateError("The published checksum for " + name + " is not in the expected form.");
	if (lower(fields[0]) != sha256File(file)) throw UpdateError("The downloaded " + name + " does not match its published checksum. Nothing was installed.");
}
std::string fileProductVersion(const fs::path& file) {
	DWORD ignored = 0;
	auto size = GetFileVersionInfoSizeW(file.c_str(), &ignored);
	if (!size) return {};
	std::vector<BYTE> block(size);
	if (!GetFileVersionInfoW(file.c_str(), 0, size, block.data())) return {};
	VS_FIXEDFILEINFO* info = nullptr; UINT length = 0;
	if (!VerQueryValueW(block.data(), L"\\", reinterpret_cast<LPVOID*>(&info), &length) || !info || length < sizeof(VS_FIXEDFILEINFO)) return {};
	return std::to_string(HIWORD(info->dwProductVersionMS)) + "." + std::to_string(LOWORD(info->dwProductVersionMS)) + "." + std::to_string(HIWORD(info->dwProductVersionLS));
}

HttpResponse httpGet(const std::wstring& url, size_t limit, const std::wstring& accept, const fs::path& toFile, const HttpProgress& progress) {
	URL_COMPONENTSW parts{sizeof(parts)};
	wchar_t host[256]{}, path[4096]{};
	parts.lpszHostName = host; parts.dwHostNameLength = 256; parts.lpszUrlPath = path; parts.dwUrlPathLength = 2048;
	std::wstring extraBuffer(2048, L'\0');
	parts.lpszExtraInfo = extraBuffer.data(); parts.dwExtraInfoLength = 2048;
	if (!WinHttpCrackUrl(url.c_str(), 0, 0, &parts)) throw FeedUnavailable("Invalid update address.");
	bool secure = parts.nScheme == INTERNET_SCHEME_HTTPS;
	if (!secure && !(parts.nScheme == INTERNET_SCHEME_HTTP && loopbackHost(host))) throw FeedUnavailable("Updates are only downloaded over HTTPS.");
	Handle session(WinHttpOpen(L"DisplayMind-updater", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0));
	if (!session) session.value = WinHttpOpen(L"DisplayMind-updater", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
	if (!session) throw FeedUnavailable("Cannot open WinHTTP: " + systemError(GetLastError()));
	WinHttpSetTimeouts(session.value, 10000, 10000, 30000, 30000);
	DWORD protocols = 0x00000800 | 0x00002000; // TLS 1.2 and 1.3
	if (!WinHttpSetOption(session.value, WINHTTP_OPTION_SECURE_PROTOCOLS, &protocols, sizeof(protocols))) { protocols = 0x00000800; WinHttpSetOption(session.value, WINHTTP_OPTION_SECURE_PROTOCOLS, &protocols, sizeof(protocols)); }
	Handle connection(WinHttpConnect(session.value, host, parts.nPort, 0));
	if (!connection) throw FeedUnavailable("Cannot connect: " + systemError(GetLastError()));
	std::wstring target = std::wstring(path, parts.dwUrlPathLength) + std::wstring(extraBuffer.c_str(), parts.dwExtraInfoLength);
	Handle request(WinHttpOpenRequest(connection.value, L"GET", target.c_str(), nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, secure ? WINHTTP_FLAG_SECURE : 0));
	if (!request) throw FeedUnavailable("Cannot start request: " + systemError(GetLastError()));
	DWORD redirects = WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP;
	WinHttpSetOption(request.value, WINHTTP_OPTION_REDIRECT_POLICY, &redirects, sizeof(redirects));
	std::wstring headers = accept.empty() ? L"" : L"Accept: " + accept;
	if (!WinHttpSendRequest(request.value, headers.empty() ? WINHTTP_NO_ADDITIONAL_HEADERS : headers.c_str(), headers.empty() ? 0 : static_cast<DWORD>(-1), WINHTTP_NO_REQUEST_DATA, 0, 0, 0) || !WinHttpReceiveResponse(request.value, nullptr))
		throw FeedUnavailable("Request failed: " + systemError(GetLastError()));
	HttpResponse response;
	DWORD status = 0, size = sizeof(status);
	WinHttpQueryHeaders(request.value, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX);
	response.status = static_cast<int>(status);
	DWORD rawSize = 0;
	WinHttpQueryHeaders(request.value, WINHTTP_QUERY_RAW_HEADERS_CRLF, WINHTTP_HEADER_NAME_BY_INDEX, WINHTTP_NO_OUTPUT_BUFFER, &rawSize, WINHTTP_NO_HEADER_INDEX);
	if (rawSize) {
		std::wstring raw(rawSize / sizeof(wchar_t) + 1, L'\0');
		if (WinHttpQueryHeaders(request.value, WINHTTP_QUERY_RAW_HEADERS_CRLF, WINHTTP_HEADER_NAME_BY_INDEX, raw.data(), &rawSize, WINHTTP_NO_HEADER_INDEX)) {
			size_t at = 0;
			while (at < raw.size()) {
				auto end = raw.find(L"\r\n", at);
				if (end == std::wstring::npos) end = raw.size();
				auto line = raw.substr(at, end - at);
				auto colon = line.find(L':');
				if (colon != std::wstring::npos && colon > 0) response.headers[lower(narrow(line.substr(0, colon)))] = trim(narrow(line.substr(colon + 1)));
				at = end + 2;
			}
		}
	}
	if (response.status != 200) return response;
	uint64_t total = 0;
	if (auto length = response.headers.find("content-length"); length != response.headers.end() && !length->second.empty() && length->second.size() < 16 && std::all_of(length->second.begin(), length->second.end(), [](char c) { return c >= '0' && c <= '9'; })) total = std::stoull(length->second);
	if (total > limit) throw UpdateError("The download has an unexpected size (" + std::to_string(total) + " bytes).");
	std::ofstream out;
	fs::path partial = toFile.empty() ? fs::path() : fs::path(toFile.wstring() + L".part");
	if (!toFile.empty()) {
		out.open(partial, std::ios::binary | std::ios::trunc);
		if (!out) throw UpdateError("Cannot write " + narrow(partial.wstring()));
	}
	uint64_t received = 0;
	std::vector<char> buffer(1 << 16);
	for (;;) {
		DWORD got = 0;
		if (!WinHttpReadData(request.value, buffer.data(), static_cast<DWORD>(buffer.size()), &got)) throw FeedUnavailable("Download interrupted: " + systemError(GetLastError()));
		if (!got) break;
		received += got;
		if (received > limit) throw UpdateError("The download is larger than expected.");
		if (toFile.empty()) response.body.append(buffer.data(), got); else out.write(buffer.data(), got);
		if (progress) progress(received, total);
	}
	if (!toFile.empty()) {
		out.close();
		if (!out) throw UpdateError("Cannot write " + narrow(partial.wstring()));
		std::error_code ec;
		fs::rename(partial, toFile, ec);
		if (ec) { fs::remove(partial, ec); throw UpdateError("Cannot save " + narrow(toFile.wstring())); }
	}
	if (total && received != total) throw FeedUnavailable("The download ended early.");
	return response;
}
std::string releaseDataFromHttp(const UpdateFeed& feed, int page) {
	auto url = feed.releasesUrl + (feed.paged && page > 1 ? L"&page=" + std::to_wstring(page) : L"");
	auto response = httpGet(url, 6 * 1024 * 1024, L"application/vnd.github+json");
	if (response.status == 200) return response.body;
	if (auto until = retryAfter(response.status, response.headers, utcMillis())) throw RateLimited(*until);
	throw FeedUnavailable("The release list answered HTTP " + std::to_string(response.status));
}

fs::path standardInstallDirectory() {
	wchar_t buffer[MAX_PATH * 2]{};
	auto length = GetEnvironmentVariableW(L"LOCALAPPDATA", buffer, MAX_PATH * 2);
	return length && length < MAX_PATH * 2 ? fs::path(buffer) / L"Programs" / L"DisplayMind" : fs::path();
}
static bool samePath(const fs::path& a, const fs::path& b) {
	std::error_code ec;
	auto x = fs::weakly_canonical(a, ec).wstring(), y = fs::weakly_canonical(b, ec).wstring();
	if (x.empty() || y.empty()) return false;
	while (!x.empty() && (x.back() == L'\\' || x.back() == L'/')) x.pop_back();
	while (!y.empty() && (y.back() == L'\\' || y.back() == L'/')) y.pop_back();
	return _wcsicmp(x.c_str(), y.c_str()) == 0;
}

UpdateChecker::UpdateChecker(UpdateConfig settings) : config(std::move(settings)) {
	if (config.runningExecutable.empty()) { try { config.runningExecutable = executable(); } catch (const std::exception&) {} }
	if (config.installDirectory.empty()) config.installDirectory = standardInstallDirectory();
	if (!config.launch) config.launch = [](const fs::path& program, const std::vector<std::wstring>& args) { startProcess(program, args, true); };
	if (!config.dataFolder.empty()) {
		try {
			auto state = Json::parse(readText(config.dataFolder / L"update-state.json"));
			if (state.has("notBefore")) notBefore = state.at("notBefore").integer();
			notified = state.str("notified");
		} catch (const std::exception&) {} // a missing or damaged state file only forgets a back-off; it is never settings
	}
}
void UpdateChecker::saveState() {
	if (config.dataFolder.empty()) return;
	try { atomicWrite(config.dataFolder / L"update-state.json", Json(Json::Object{{"notBefore", notBefore}, {"notified", notified}}).dump() + "\n"); } catch (const std::exception&) {}
}
void UpdateChecker::publish(const std::function<void(UpdateState&)>& change) {
	{ std::lock_guard<std::mutex> lock(mutex); change(current); }
	if (config.changed) config.changed();
}
bool UpdateChecker::begin(bool manual) {
	bool waiting = false;
	int64_t until = 0;
	{
		std::lock_guard<std::mutex> lock(mutex);
		auto phase = current.phase;
		if (phase == UpdatePhase::checking) { manualWaiting = manualWaiting || manual; return false; }
		if (phase == UpdatePhase::installing || phase == UpdatePhase::relaunching) return false;
		if (!manual && presenting) return false;
		if (notBefore > config.now()) { waiting = true; until = notBefore; }
		else manualWaiting = manual;
	}
	if (waiting) {
		if (manual) publish([&](UpdateState& s) { s.phase = UpdatePhase::limited; s.until = until; });
		return false;
	}
	publish([](UpdateState& s) { s.phase = UpdatePhase::checking; s.message.clear(); });
	return true;
}
void UpdateChecker::check(bool manual) { if (begin(manual)) finish(); }
bool UpdateChecker::due() const {
	const int64_t last = answered, now = config.now();
	return !last || now < last || now - last >= 24LL * 60 * 60 * 1000;
}
void UpdateChecker::finish() {
	std::optional<ReleaseUpdate> found;
	std::optional<int64_t> limitedUntil;
	bool failed = false;
	try {
		for (int page = 1; page <= 5; ++page) {
			auto scan = scanReleases(config.fetch(config.feed, page), config.installedVersion, config.feed);
			if (scan.update) { found = scan.update; break; }
			if (scan.sawWindowsRelease || !config.feed.paged || scan.releases < 100) break;
		}
	} catch (const RateLimited& limit) { limitedUntil = limit.until; }
	catch (const std::exception& e) { failed = true; if (config.log) config.log(e.what()); }
	bool shown;
	{ std::lock_guard<std::mutex> lock(mutex); shown = manualWaiting || presenting; manualWaiting = false; }
	if (limitedUntil) { notBefore = *limitedUntil; saveState(); }
	else if (!failed) answered = config.now();
	if (found) {
		bool announce = !shown && notified != found->version;
		notified = found->version; saveState();
		publish([&](UpdateState& s) { s.available = found; s.update = found; s.phase = UpdatePhase::available; });
		if (announce && config.announce) config.announce(*found);
	} else if (limitedUntil) {
		publish([&](UpdateState& s) { s.phase = shown ? UpdatePhase::limited : UpdatePhase::idle; s.until = *limitedUntil; });
	} else if (failed) {
		publish([&](UpdateState& s) { s.phase = shown ? UpdatePhase::unreachable : UpdatePhase::idle; });
	} else {
		publish([&](UpdateState& s) { s.available.reset(); s.update.reset(); s.phase = shown ? UpdatePhase::current : UpdatePhase::idle; });
	}
}
void UpdateChecker::showAvailable() {
	{
		std::lock_guard<std::mutex> lock(mutex);
		if (!current.available) return;
		if (current.phase == UpdatePhase::checking) { manualWaiting = true; return; }
		if (current.phase == UpdatePhase::installing || current.phase == UpdatePhase::relaunching) return;
	}
	publish([](UpdateState& s) { s.phase = UpdatePhase::available; s.update = s.available; });
}
void UpdateChecker::dismiss() {
	publish([&](UpdateState& s) {
		manualWaiting = false;
		if (s.phase != UpdatePhase::checking && s.phase != UpdatePhase::installing && s.phase != UpdatePhase::relaunching) s.phase = s.available ? UpdatePhase::available : UpdatePhase::idle;
	});
}
void UpdateChecker::checkTarget() const {
	if (config.installDirectory.empty() || config.runningExecutable.empty() || !samePath(config.runningExecutable.parent_path(), config.installDirectory))
		throw UpdateError("This copy of DisplayMind was not installed by its setup program, so it cannot update itself. Download the installer in your browser instead.");
}
void UpdateChecker::install() {
	std::optional<ReleaseUpdate> offer;
	{
		std::lock_guard<std::mutex> lock(mutex);
		if (current.phase != UpdatePhase::available || !current.update) return;
		offer = current.update;
	}
	auto fail = [&](const std::string& message) { publish([&](UpdateState& s) { s.phase = UpdatePhase::failed; s.message = message; s.update = offer; }); };
	auto guard = [&] { if (auto block = recoveryBlock(config.dataFolder); !block.empty()) throw UpdateError(block); };
	fs::path work;
	try {
		checkTarget();
		guard();
		if (!isNewerVersion(offer->version, config.installedVersion)) throw UpdateError("DisplayMind " + offer->version + " is not newer than the installed " + config.installedVersion + ".");
		publish([&](UpdateState& s) { s.phase = UpdatePhase::installing; s.step = InstallStep::downloading; s.progress = -1; });
		std::error_code ec;
		auto temporary = fs::temp_directory_path(ec);
		for (fs::directory_iterator it(temporary, ec), end; !ec && it != end; it.increment(ec)) { // older attempts, best effort
			std::error_code stat;
			auto name = it->path().filename().wstring();
			if (name.rfind(L"DisplayMind-update-", 0) == 0 && fs::file_time_type::clock::now() - fs::last_write_time(it->path(), stat) > std::chrono::hours(24)) fs::remove_all(it->path(), stat);
		}
		work = temporary / (L"DisplayMind-update-" + wide(temporaryName()));
		fs::create_directories(work);
		auto setup = work / wide(offer->setupName()), sum = work / wide(offer->setupName() + ".sha256");
		auto response = httpGet(offer->downloadUrl, 64u << 20, L"application/octet-stream", setup, [&](uint64_t got, uint64_t total) {
			publish([&](UpdateState& s) { s.progress = total ? double(got) / double(total) : -1; });
		});
		if (response.status == 403 || response.status == 429) throw UpdateError("GitHub is limiting downloads right now. Try again later.");
		if (response.status != 200) throw UpdateError("Downloading " + offer->setupName() + " failed (HTTP " + std::to_string(response.status) + ").");
		response = httpGet(offer->checksumUrl, 4096);
		if (response.status != 200) throw UpdateError("Downloading the checksum failed (HTTP " + std::to_string(response.status) + ").");
		publish([](UpdateState& s) { s.step = InstallStep::verifying; s.progress = -1; });
		checkChecksum(setup, response.body, offer->setupName());
		auto version = fileProductVersion(setup);
		if (version != offer->version) throw UpdateError("The downloaded setup program is version " + (version.empty() ? std::string("unknown") : version) + ", not the advertised " + offer->version + ". Nothing was installed.");
		guard();
		publish([](UpdateState& s) { s.step = InstallStep::replacing; });
		std::vector<std::wstring> args{L"/S", L"/UPDATE", L"/RELAUNCH"};
		args.insert(args.end(), config.setupArguments.begin(), config.setupArguments.end());
		config.launch(setup, args);
	} catch (const std::exception& e) {
		if (!work.empty()) { std::error_code ec; fs::remove_all(work, ec); }
		fail(e.what());
		return;
	}
	publish([&](UpdateState& s) { s.phase = UpdatePhase::relaunching; });
	if (config.quit) config.quit();
}
}
namespace dm {
int runInstallUpdate(const fs::path& dataFolder, const fs::path& resultFile) {
	UpdateConfig config;
	config.dataFolder = dataFolder;
	wchar_t root[1024]{};
	if (auto n = GetEnvironmentVariableW(L"DISPLAYMIND_SETUP_TESTROOT", root, 1024); n && n < 1024) {
		config.installDirectory = fs::path(root) / L"App";
		config.setupArguments.push_back(L"/TESTROOT=" + std::wstring(root));
	}
	std::string log;
	config.log = [&](const std::string& line) { log += line + "\n"; };
	UpdateChecker checker(std::move(config));
	checker.check(true);
	if (checker.state().phase == UpdatePhase::available) checker.install();
	auto s = checker.state();
	std::string status = s.phase == UpdatePhase::relaunching ? "installing" : s.phase == UpdatePhase::current ? "current" : s.phase == UpdatePhase::failed ? "failed" : s.phase == UpdatePhase::limited ? "limited" : "unreachable";
	Json::Object report{{"status", status}, {"installedVersion", DM_VERSION_STRING}, {"message", s.message}, {"log", log}};
	if (s.update) report["version"] = s.update->version;
	atomicWrite(resultFile, Json(report).dump() + "\n");
	return status == "installing" || status == "current" ? 0 : 1;
}
}
