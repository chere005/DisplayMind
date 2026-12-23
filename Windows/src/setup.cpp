// DisplayMind per-user installer. One native executable carries the app as resources, needs no administrator rights and no
// installer toolchain. `DisplayMind-Setup-<version>-x64.exe` installs, updates in place, and (as Uninstall.exe, a copy of itself)
// uninstalls. See Windows/README.md for the switches.
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <tlhelp32.h>
#include <uxtheme.h>
#include <dwmapi.h>
#include <winver.h>
#include "ui_kit.hpp"
#include "guards.hpp"
#include "version.h"
#include <atomic>
#include <fstream>
#include <functional>
#include <memory>
#include <string_view>
#include <thread>

namespace fs = std::filesystem;
using namespace dm::kit;

namespace {
constexpr int kOk = 0, kFailed = 1, kBlocked = 2, kBusy = 3;
constexpr UINT WM_STEP = WM_APP + 1, WM_FINISHED = WM_APP + 2;
constexpr int ID_SECONDARY = 901, ID_PRIMARY = 902, ID_CHECK = 903, ID_LICENSE = 904;
constexpr UINT_PTR ID_ANIMATE = 1;

struct Options {
	bool silent = false, uninstall = false, deleteData = false, update = false, relaunch = false, launch = false, preview = false, dark = false, forceTheme = false;
	std::wstring testRoot, previewPage;
	fs::path renderTo;
};
constexpr const wchar_t* kStartMenuFolder = L"UtilityMind";
struct Environment {
	fs::path install, data, startMenu, log;
	std::wstring uninstallKey, runKey;
	bool test = false;
	fs::path app() const { return install / L"DisplayMind.exe"; }
	fs::path uninstaller() const { return install / L"Uninstall.exe"; }
	// Shortcuts live in the shared UtilityMind Start menu folder; the old top-level shortcut is removed on install and uninstall.
	fs::path startMenuFolder() const { return startMenu / kStartMenuFolder; }
	fs::path shortcut() const { return startMenuFolder() / L"DisplayMind.lnk"; }
	fs::path legacyShortcut() const { return startMenu / L"DisplayMind.lnk"; }
};
struct Outcome { int code = kOk; std::wstring message; };
struct Payload { const wchar_t* resource; const wchar_t* name; };
const Payload kPayload[] = {{L"PAYLOAD_EXE", L"DisplayMind.exe"}, {L"PAYLOAD_README", L"README.md"}, {L"PAYLOAD_LICENSE", L"LICENSE"}, {L"PAYLOAD_NOTICES", L"THIRD-PARTY-NOTICES.txt"}, {L"PAYLOAD_VERIFY", L"verification.json"}};
const wchar_t* kVersion = DM_VERSION_WIDE;

std::wstring lowerCase(std::wstring s) { for (auto& c : s) c = wchar_t(towlower(c)); return s; }
std::wstring known(const KNOWNFOLDERID& id) {
	PWSTR p = nullptr; if (FAILED(SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, nullptr, &p))) throw std::runtime_error("Cannot locate a Windows folder");
	std::wstring out = p; CoTaskMemFree(p); return out;
}
std::string utf8(const std::wstring& s) {
	if (s.empty()) return {}; int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr);
	std::string out(size_t(n), 0); WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n, nullptr, nullptr); return out;
}
std::wstring fromUtf8(const std::string& s) {
	if (s.empty()) return {}; int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0);
	std::wstring out(size_t(n), 0); MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), out.data(), n); return out;
}
std::wstring errorText(DWORD code) {
	wchar_t* text = nullptr; FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0, reinterpret_cast<wchar_t*>(&text), 0, nullptr);
	std::wstring out = text ? text : L"Windows error " + std::to_wstring(code); if (text) LocalFree(text);
	while (!out.empty() && (out.back() == L'\r' || out.back() == L'\n' || out.back() == L' ')) out.pop_back();
	return out;
}
std::runtime_error problem(const std::wstring& text) { return std::runtime_error(utf8(text)); }

Environment environmentFor(const Options& o) {
	Environment e;
	if (!o.testRoot.empty()) {
		// Test-only redirect: everything the setup touches moves under a folder in %TEMP%, and the registry keys under a
		// throwaway HKCU\Software\DisplayMind-Test subtree. The real install, Start menu and uninstall entry are never reached.
		wchar_t temp[MAX_PATH * 2]{}; GetTempPathW(MAX_PATH * 2, temp);
		std::error_code ec;
		auto root = fs::weakly_canonical(fs::path(o.testRoot), ec), base = fs::weakly_canonical(fs::path(temp), ec);
		auto r = lowerCase(root.wstring()), b = lowerCase(base.wstring());
		if (r.size() <= b.size() || r.compare(0, b.size(), b) != 0) throw problem(L"/TESTROOT must be a folder inside the temporary directory.");
		e.test = true; e.install = root / L"App"; e.data = root / L"Data"; e.startMenu = root / L"StartMenu"; e.log = root / L"setup.log";
		unsigned hash = 2166136261u; for (auto c : r) hash = (hash ^ unsigned(c)) * 16777619u;
		auto key = L"Software\\DisplayMind-Test\\" + std::to_wstring(hash);
		e.uninstallKey = key + L"\\Uninstall\\DisplayMind"; e.runKey = key + L"\\Run";
		return e;
	}
	e.install = fs::path(known(FOLDERID_LocalAppData)) / L"Programs" / L"DisplayMind";
	e.data = fs::path(known(FOLDERID_LocalAppData)) / L"DisplayMind";
	e.startMenu = fs::path(known(FOLDERID_Programs));
	wchar_t temp[MAX_PATH * 2]{}; GetTempPathW(MAX_PATH * 2, temp); e.log = fs::path(temp) / L"DisplayMind-Setup.log";
	e.uninstallKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\DisplayMind";
	e.runKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
	return e;
}
void logLine(const Environment& e, const std::wstring& text) {
	std::error_code ec; fs::create_directories(e.log.parent_path(), ec);
	std::ofstream out(e.log, std::ios::app | std::ios::binary); if (!out) return;
	SYSTEMTIME t{}; GetLocalTime(&t); char stamp[32]; sprintf_s(stamp, "%04d-%02d-%02d %02d:%02d:%02d ", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
	out << stamp << utf8(text) << "\r\n";
}

// ---- files ----
struct Resource { const void* data = nullptr; DWORD size = 0; };
Resource resource(const wchar_t* name) {
	auto found = FindResourceW(nullptr, name, RT_RCDATA); if (!found) throw problem(L"This setup program is incomplete.");
	auto loaded = LoadResource(nullptr, found); auto size = SizeofResource(nullptr, found);
	if (!loaded || !size) throw problem(L"This setup program is incomplete.");
	return {LockResource(loaded), size};
}
// Use the same embedded files that setup writes to disk. A multiline EDIT needs CRLF.
std::wstring licenseText() {
	std::string text;
	for (auto name : {L"PAYLOAD_LICENSE", L"PAYLOAD_NOTICES"}) {
		auto file = resource(name);
		if (!text.empty()) text += "\r\n\r\n";
		for (char c : std::string_view(static_cast<const char*>(file.data), file.size)) {
			if (c == '\n' && (text.empty() || text.back() != '\r')) text += '\r';
			text += c;
		}
	}
	return fromUtf8(text);
}
void writeFile(const fs::path& path, const void* data, DWORD size) {
	HANDLE h = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
	if (h == INVALID_HANDLE_VALUE) throw problem(L"Cannot write " + path.wstring() + L": " + errorText(GetLastError()));
	DWORD written = 0; bool ok = WriteFile(h, data, size, &written, nullptr) && written == size && FlushFileBuffers(h); auto error = GetLastError(); CloseHandle(h);
	if (!ok) { DeleteFileW(path.c_str()); throw problem(L"Cannot write " + path.wstring() + L": " + errorText(error)); }
}
std::wstring fileVersion(const fs::path& file) {
	DWORD ignored = 0; auto size = GetFileVersionInfoSizeW(file.c_str(), &ignored); if (!size) return {};
	std::vector<BYTE> block(size); if (!GetFileVersionInfoW(file.c_str(), 0, size, block.data())) return {};
	VS_FIXEDFILEINFO* info = nullptr; UINT length = 0;
	if (!VerQueryValueW(block.data(), L"\\", reinterpret_cast<LPVOID*>(&info), &length) || !info) return {};
	return std::to_wstring(HIWORD(info->dwProductVersionMS)) + L"." + std::to_wstring(LOWORD(info->dwProductVersionMS)) + L"." + std::to_wstring(HIWORD(info->dwProductVersionLS));
}
bool samePath(const fs::path& a, const fs::path& b) { std::error_code ec; return lowerCase(fs::weakly_canonical(a, ec).wstring()) == lowerCase(fs::weakly_canonical(b, ec).wstring()); }

// ---- running copies ----
struct Running {
	std::vector<DWORD> ids; std::vector<HANDLE> handles;
	Running() = default; Running(const Running&) = delete; Running& operator=(const Running&) = delete;
	~Running() { for (auto h : handles) CloseHandle(h); }
};
void findRunning(const Environment& e, Running& out) {
	HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0); if (snapshot == INVALID_HANDLE_VALUE) return;
	PROCESSENTRY32W entry{}; entry.dwSize = sizeof(entry);
	for (bool more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
		if (_wcsicmp(entry.szExeFile, L"DisplayMind.exe") != 0) continue;
		HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, entry.th32ProcessID); if (!process) continue;
		wchar_t path[MAX_PATH * 4]{}; DWORD length = MAX_PATH * 4;
		if (QueryFullProcessImageNameW(process, 0, path, &length) && samePath(path, e.app())) { out.ids.push_back(entry.th32ProcessID); out.handles.push_back(process); }
		else CloseHandle(process);
	}
	CloseHandle(snapshot);
}
// Asks the running copy to quit through the command its tray Quit uses (C_QUIT, shared by every Windows release). A copy that
// is applying or restoring refuses, and setup then stops with the installed files untouched.
bool closeRunning(const Environment& e, bool& wasRunning) {
	Running running; findRunning(e, running);
	wasRunning = !running.ids.empty();
	if (!wasRunning) return true;
	struct Context { const std::vector<DWORD>* ids; } context{&running.ids};
	// A copy that is still starting has no window yet, so the request is repeated until it quits or the time is up.
	for (int attempt = 0; attempt < 30; ++attempt) {
		EnumWindows([](HWND window, LPARAM state) -> BOOL {
			DWORD pid = 0; GetWindowThreadProcessId(window, &pid);
			for (auto id : *reinterpret_cast<Context*>(state)->ids) if (id == pid) PostMessageW(window, WM_COMMAND, 203, 0);
			return TRUE;
		}, reinterpret_cast<LPARAM>(&context));
		if (WaitForMultipleObjects(DWORD(running.handles.size()), running.handles.data(), TRUE, 500) != WAIT_TIMEOUT) return true;
	}
	return false;
}
void startApp(const Environment& e, bool background) {
	std::wstring command = L"\"" + e.app().wstring() + L"\"";
	if (background) command += L" --background";
	if (e.test) command += L" --data-dir \"" + e.data.wstring() + L"\"";
	STARTUPINFOW si{}; si.cb = sizeof(si); PROCESS_INFORMATION pi{};
	if (CreateProcessW(e.app().c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, e.install.c_str(), &si, &pi)) { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
}

// ---- registry and shortcut ----
void setString(HKEY key, const wchar_t* name, const std::wstring& value) { RegSetValueExW(key, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()), DWORD((value.size() + 1) * sizeof(wchar_t))); }
void setNumber(HKEY key, const wchar_t* name, DWORD value) { RegSetValueExW(key, name, 0, REG_DWORD, reinterpret_cast<const BYTE*>(&value), sizeof(value)); }
void registerUninstall(const Environment& e, DWORD sizeKb) {
	HKEY key = nullptr;
	if (RegCreateKeyExW(HKEY_CURRENT_USER, e.uninstallKey.c_str(), 0, nullptr, 0, KEY_WRITE, nullptr, &key, nullptr) != ERROR_SUCCESS) throw problem(L"Cannot register DisplayMind with Windows Settings.");
	auto quoted = L"\"" + e.uninstaller().wstring() + L"\"";
	SYSTEMTIME t{}; GetLocalTime(&t); wchar_t date[16]; swprintf_s(date, L"%04d%02d%02d", t.wYear, t.wMonth, t.wDay);
	setString(key, L"DisplayName", L"DisplayMind"); setString(key, L"DisplayIcon", e.app().wstring() + L",0"); setString(key, L"DisplayVersion", kVersion);
	setString(key, L"Publisher", L"Sean Cheren"); setString(key, L"InstallLocation", e.install.wstring()); setString(key, L"InstallDate", date);
	setString(key, L"UninstallString", quoted + L" /UNINSTALL"); setString(key, L"QuietUninstallString", quoted + L" /UNINSTALL /S");
	setString(key, L"URLInfoAbout", L"https://github.com/chere005/DisplayMind"); setString(key, L"Comments", L"" DM_DESCRIPTION);
	setNumber(key, L"EstimatedSize", sizeKb); setNumber(key, L"NoModify", 1); setNumber(key, L"NoRepair", 1);
	RegCloseKey(key);
}
void makeShortcut(const Environment& e) {
	std::error_code ec; fs::create_directories(e.startMenuFolder(), ec);
	IShellLinkW* link = nullptr;
	if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&link)))) throw problem(L"Cannot create the Start menu shortcut.");
	link->SetPath(e.app().c_str()); link->SetWorkingDirectory(e.install.c_str()); link->SetDescription(L"" DM_DESCRIPTION); link->SetIconLocation(e.app().c_str(), 0);
	IPersistFile* file = nullptr; HRESULT hr = link->QueryInterface(IID_PPV_ARGS(&file));
	if (SUCCEEDED(hr)) { hr = file->Save(e.shortcut().c_str(), TRUE); file->Release(); }
	link->Release();
	if (FAILED(hr)) throw problem(L"Cannot save the Start menu shortcut.");
	fs::remove(e.legacyShortcut(), ec); // upgrade from the old top-level shortcut
}
// The Run value belongs to the app's Open at login switch. It is only ever removed when it points at this install.
bool runValueIsOurs(const Environment& e) {
	wchar_t command[4096]{}; DWORD bytes = sizeof(command) - sizeof(wchar_t);
	if (RegGetValueW(HKEY_CURRENT_USER, e.runKey.c_str(), L"DisplayMind", RRF_RT_REG_SZ, nullptr, command, &bytes) != ERROR_SUCCESS) return false;
	return lowerCase(command).find(lowerCase(e.app().wstring())) != std::wstring::npos;
}

using Progress = std::function<void(int, const wchar_t*)>;
std::wstring blockMessage(const Environment& e) { auto text = dm::recoveryBlock(e.data); return text.empty() ? std::wstring() : fromUtf8(text); }

Outcome install(const Options& o, const Environment& e, const Progress& progress) {
	Outcome result;
	bool wasRunning = false, closed = false;
	std::vector<std::pair<fs::path, bool>> swapped; // destination, had a previous copy
	auto stamp = std::to_wstring(GetTickCount64());
	try {
		progress(4, L"Checking for a display change in progress…");
		if (auto block = blockMessage(e); !block.empty()) { result.code = kBlocked; result.message = block; return result; }
		progress(10, L"Closing DisplayMind…");
		if (!closeRunning(e, wasRunning)) { result.code = kBusy; result.message = L"DisplayMind is busy and did not quit. The installed copy was left as it is."; return result; }
		closed = wasRunning;
		if (auto block = blockMessage(e); !block.empty()) { result.code = kBlocked; result.message = block; if (closed) startApp(e, true); return result; }
		progress(25, L"Copying files…");
		fs::create_directories(e.install);
		std::vector<std::pair<std::wstring, Resource>> files;
		DWORD total = 0;
		for (const auto& item : kPayload) { auto r = resource(item.resource); files.push_back({item.name, r}); total += r.size; }
		for (const auto& [name, r] : files) writeFile(e.install / (name + L".new"), r.data, r.size);
		wchar_t self[MAX_PATH * 2]{}; GetModuleFileNameW(nullptr, self, MAX_PATH * 2);
		auto selfSize = fs::file_size(self);
		bool copyUninstaller = !samePath(self, e.uninstaller());
		if (copyUninstaller) { std::error_code ec; fs::copy_file(self, e.install / L"Uninstall.exe.new", fs::copy_options::overwrite_existing, ec); if (ec) throw problem(L"Cannot copy the uninstaller."); }
		progress(50, L"Replacing the installed version…");
		std::vector<std::wstring> names; for (const auto& [name, r] : files) { (void)r; names.push_back(name); }
		if (copyUninstaller) names.push_back(L"Uninstall.exe");
		for (const auto& name : names) {
			auto destination = e.install / name, fresh = e.install / (name + L".new"), previous = e.install / (name + L".previous");
			bool had = fs::exists(destination);
			if (had && !MoveFileExW(destination.c_str(), previous.c_str(), MOVEFILE_REPLACE_EXISTING)) throw problem(L"Cannot replace " + name + L": " + errorText(GetLastError()));
			swapped.push_back({destination, had});
			if (!MoveFileExW(fresh.c_str(), destination.c_str(), MOVEFILE_REPLACE_EXISTING)) throw problem(L"Cannot install " + name + L": " + errorText(GetLastError()));
		}
		progress(70, L"Checking the installed program…");
		auto report = e.install / (L"diagnostics-" + stamp + L".json");
		{
			std::wstring command = L"\"" + e.app().wstring() + L"\" --diagnostics \"" + report.wstring() + L"\"";
			STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE; PROCESS_INFORMATION pi{};
			if (!CreateProcessW(e.app().c_str(), command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, e.install.c_str(), &si, &pi)) throw problem(L"The installed DisplayMind does not start: " + errorText(GetLastError()));
			if (WaitForSingleObject(pi.hProcess, 30000) != WAIT_OBJECT_0) { TerminateProcess(pi.hProcess, 1); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); throw problem(L"The installed DisplayMind did not finish its self-check."); }
			DWORD code = 1; GetExitCodeProcess(pi.hProcess, &code); CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
			std::string text; { std::ifstream in(report, std::ios::binary); text.assign((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>()); } std::error_code ec; fs::remove(report, ec);
			if (code != 0 || text.find("\"version\": \"" + utf8(kVersion) + "\"") == std::string::npos || text.find("\"readOnly\": true") == std::string::npos) throw problem(L"The installed DisplayMind failed its self-check.");
		}
		progress(82, L"Adding the Start menu shortcut…");
		makeShortcut(e);
		progress(90, L"Registering with Windows Settings…");
		registerUninstall(e, DWORD((uint64_t(total) + selfSize) / 1024));
		// An in-place upgrade keeps the same icon location. Refresh only the app and its shortcut.
		if (!e.test) {
			SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, e.app().c_str(), nullptr);
			SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, e.shortcut().c_str(), nullptr);
			SHChangeNotify(SHCNE_DELETE, SHCNF_PATHW, e.legacyShortcut().c_str(), nullptr);
		}
		// Open at login keeps whatever the app registered: the install path never changes, so its Run value stays valid.
		progress(96, L"Cleaning up…");
		std::error_code ec;
		for (const auto& name : names) fs::remove(e.install / (name + L".previous"), ec);
		progress(100, L"Done");
		// A copy that was running (or an update, which asks for it) is reopened in the tray; Launch opens the window.
		if (closed || o.relaunch) startApp(e, true);
		else if (o.launch) startApp(e, false);
		return result;
	} catch (const std::exception& ex) {
		for (auto it = swapped.rbegin(); it != swapped.rend(); ++it) { // put back what was there
			auto previous = it->first; previous += L".previous";
			if (it->second) MoveFileExW(previous.c_str(), it->first.c_str(), MOVEFILE_REPLACE_EXISTING); else DeleteFileW(it->first.c_str());
		}
		std::error_code ec; for (const auto& item : kPayload) fs::remove(e.install / (std::wstring(item.name) + L".new"), ec);
		fs::remove(e.install / L"Uninstall.exe.new", ec);
		if (closed || o.relaunch) startApp(e, true); // whatever was running is reopened, still the old version
		result.code = kFailed; result.message = fromUtf8(ex.what()) + L"\n\nThe previous DisplayMind, if any, was put back.";
		return result;
	}
}

void removeTree(const fs::path& path) { std::error_code ec; fs::remove_all(path, ec); }
Outcome uninstall(const Options& o, const Environment& e, const Progress& progress) {
	Outcome result;
	try {
		progress(5, L"Checking for a display change in progress…");
		if (auto block = blockMessage(e); !block.empty()) { result.code = kBlocked; result.message = block; return result; }
		progress(15, L"Closing DisplayMind…");
		bool wasRunning = false;
		if (!closeRunning(e, wasRunning)) { result.code = kBusy; result.message = L"DisplayMind is busy and did not quit. Nothing was removed."; return result; }
		progress(35, L"Removing the Open at login entry…");
		if (runValueIsOurs(e)) { HKEY key = nullptr; if (RegOpenKeyExW(HKEY_CURRENT_USER, e.runKey.c_str(), 0, KEY_SET_VALUE, &key) == ERROR_SUCCESS) { RegDeleteValueW(key, L"DisplayMind"); RegCloseKey(key); } }
		progress(50, L"Removing the Start menu shortcut…");
		std::error_code ec; fs::remove(e.shortcut(), ec); fs::remove(e.legacyShortcut(), ec);
		RemoveDirectoryW(e.startMenuFolder().c_str()); // only succeeds when no other UtilityMind app left a shortcut there
		progress(60, L"Removing program files…");
		for (const auto& item : kPayload) { fs::remove(e.install / item.name, ec); fs::remove(e.install / (std::wstring(item.name) + L".previous"), ec); }
		fs::remove(e.install / L"Uninstall.exe", ec);
		for (fs::directory_iterator it(e.install, ec), end; !ec && it != end; it.increment(ec)) {
			auto leaf = it->path().filename().wstring();
			if (it->is_directory() && (leaf.rfind(L"previous-", 0) == 0 || leaf.rfind(L"update-", 0) == 0)) removeTree(it->path());
		}
		RemoveDirectoryW(e.install.c_str()); // only succeeds when nothing else lives there
		progress(80, L"Removing the Windows Settings entry…");
		RegDeleteTreeW(HKEY_CURRENT_USER, e.uninstallKey.c_str());
		if (o.deleteData) { progress(90, L"Deleting presets and settings…"); if (!e.data.empty() && e.data.filename() != fs::path()) removeTree(e.data); }
		progress(100, L"Done");
		return result;
	} catch (const std::exception& ex) { result.code = kFailed; result.message = fromUtf8(ex.what()); return result; }
}

// Uninstall.exe cannot delete itself while it runs, so the copy in the install folder hands over to a copy in %TEMP% and that
// copy removes itself afterwards. Returns true when this process handed over (and `code` is the helper's exit code).
bool handOver(const Environment& e, int& code) {
	wchar_t self[MAX_PATH * 2]{}; GetModuleFileNameW(nullptr, self, MAX_PATH * 2);
	if (!samePath(fs::path(self).parent_path(), e.install)) return false;
	wchar_t temp[MAX_PATH * 2]{}; GetTempPathW(MAX_PATH * 2, temp);
	auto folder = fs::path(temp) / (L"DisplayMind-uninstall-" + std::to_wstring(GetTickCount64()));
	std::error_code ec; fs::create_directories(folder, ec);
	auto copy = folder / L"Uninstall.exe"; fs::copy_file(self, copy, ec); if (ec) return false;
	std::wstring line = GetCommandLineW(), args;
	if (!line.empty() && line[0] == L'"') { auto close = line.find(L'"', 1); args = close == std::wstring::npos ? L"" : line.substr(close + 1); }
	else { auto space = line.find(L' '); args = space == std::wstring::npos ? L"" : line.substr(space); }
	std::wstring command = L"\"" + copy.wstring() + L"\"" + args;
	STARTUPINFOW si{}; si.cb = sizeof(si); PROCESS_INFORMATION pi{};
	if (!CreateProcessW(copy.c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, folder.c_str(), &si, &pi)) return false;
	WaitForSingleObject(pi.hProcess, INFINITE); DWORD exitCode = 1; GetExitCodeProcess(pi.hProcess, &exitCode); CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
	code = int(exitCode); return true;
}
void deleteSelfLater(const Environment& e) {
	wchar_t self[MAX_PATH * 2]{}; GetModuleFileNameW(nullptr, self, MAX_PATH * 2);
	auto folder = fs::path(self).parent_path();
	if (folder.filename().wstring().rfind(L"DisplayMind-uninstall-", 0) != 0) return;
	// The first-stage Uninstall.exe in the install folder is still running until this process ends; the shell waits for it.
	// A hidden console, not a detached one: ping inherits it. With none to inherit, Windows opens a window for ping.
	std::wstring command = L"cmd.exe /d /c ping -n 4 127.0.0.1 >nul & del /f /q \"" + e.uninstaller().wstring() + L"\" & rd \"" + e.install.wstring() + L"\" & rd /s /q \"" + folder.wstring() + L"\"";
	STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE; PROCESS_INFORMATION pi{};
	if (CreateProcessW(nullptr, command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
}

// ---- the window ----
enum class PageId { welcome, upgrade, installing, done, error, busy, uninstall, uninstalling, removed };
struct View { std::wstring title, message, check, secondary, primary; bool checkOn = false, busy = false, warn = false; int percent = -1; };

class Wizard {
public:
	HWND hwnd = nullptr, secondary = nullptr, primary = nullptr, check = nullptr, license = nullptr;
	HINSTANCE instance;
	Options options; Environment env;
	PageId page = PageId::welcome;
	View view; Outcome outcome; std::wstring installedVersion, stepText;
	bool dark; float dpi = 1, animation = 0; int percent = 0;
	HBRUSH background = nullptr; HFONT font = nullptr;
	RectF titleRect, messageRect, barRect;
	std::thread worker; bool launchChecked = true, deleteChecked = false, running = false;
	Wizard(HINSTANCE i, Options o, Environment e) : instance(i), options(std::move(o)), env(std::move(e)), dark(options.forceTheme ? options.dark : systemDark()) {
		WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc); wc.lpfnWndProc = procedure; wc.hInstance = instance; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = L"DisplayMind.Setup"; wc.hIcon = static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(101), IMAGE_ICON, 32, 32, LR_DEFAULTCOLOR));
		RegisterClassExW(&wc);
		hwnd = CreateWindowExW(WS_EX_CONTROLPARENT, L"DisplayMind.Setup", options.uninstall ? L"DisplayMind uninstall" : L"DisplayMind setup", WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, 600, 300, nullptr, nullptr, instance, this);
		if (!hwnd) throw problem(L"Cannot create the setup window.");
		SendMessageW(hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(wc.hIcon));
		dpi = GetDpiForWindow(hwnd) / 96.0f;
		auto button = [&](int id) { return CreateWindowExW(0, L"BUTTON", L"", WS_CHILD | BS_OWNERDRAW | WS_TABSTOP, 0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(id)), instance, nullptr); };
		secondary = button(ID_SECONDARY); primary = button(ID_PRIMARY);
		check = CreateWindowExW(0, L"BUTTON", L"", WS_CHILD | WS_TABSTOP | BS_AUTOCHECKBOX, 0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(ID_CHECK)), instance, nullptr);
		SetWindowTheme(check, L"", L"");
		if (!options.uninstall) {
			auto text = licenseText();
			license = CreateWindowExW(0, L"EDIT", nullptr, WS_CHILD | WS_TABSTOP | WS_BORDER | WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL,
				0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(ID_LICENSE)), instance, nullptr);
			if (!license || !SetWindowTextW(license, text.c_str()) || GetWindowTextLengthW(license) != int(text.size()))
				throw problem(L"Setup could not display the license and notices.");
		}
		theme();
	}
	Wizard(const Wizard&) = delete; Wizard& operator=(const Wizard&) = delete;
	~Wizard() { if (worker.joinable()) worker.join(); if (hwnd) DestroyWindow(hwnd); if (background) DeleteObject(background); if (font) DeleteObject(font); }
	int px(float v) const { return int(std::lround(v * dpi)); }
	void theme() {
		BOOL immersive = dark; DwmSetWindowAttribute(hwnd, 20, &immersive, sizeof(immersive));
		if (background) DeleteObject(background); background = CreateSolidBrush(palette(dark).bg);
		if (font) DeleteObject(font); font = CreateFontW(-px(13.5f), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Source Sans 3");
		SendMessageW(check, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
		if (license) {
			SendMessageW(license, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
			SendMessageW(license, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, MAKELPARAM(px(8), px(8)));
			SetWindowTheme(license, dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
		}
	}
	void detect() {
		installedVersion = fs::exists(env.app()) ? fileVersion(env.app()) : L"";
		if (installedVersion.empty() && fs::exists(env.app())) installedVersion = L"an earlier version";
	}
	PageId startPage() { if (options.uninstall) return PageId::uninstall; detect(); return installedVersion.empty() ? PageId::welcome : PageId::upgrade; }
	View make() const {
		View v; auto where = env.install.wstring();
		switch (page) {
		case PageId::welcome: v.title = L"Install DisplayMind " + std::wstring(kVersion); v.message = L"" DM_DESCRIPTION L". DisplayMind installs for your account only, in\n" + where + L"\nNo administrator rights are needed, and nothing is installed system-wide."; v.check = L"Open DisplayMind when setup finishes"; v.checkOn = launchChecked; v.secondary = L"Cancel"; v.primary = L"Install"; break;
		case PageId::upgrade: v.title = L"Update DisplayMind to " + std::wstring(kVersion); v.message = L"DisplayMind " + installedVersion + L" is installed. Setup replaces it in place. A running DisplayMind is closed and reopened, and your presets, rules and settings in " + env.data.wstring() + L" are not touched."; v.check = L"Open DisplayMind when setup finishes"; v.checkOn = launchChecked; v.secondary = L"Cancel"; v.primary = L"Update"; break;
		case PageId::installing: v.title = (installedVersion.empty() ? L"Installing DisplayMind " : L"Updating DisplayMind to ") + std::wstring(kVersion); v.message = stepText; v.busy = true; v.percent = percent; break;
		case PageId::done: v.title = L"DisplayMind " + std::wstring(kVersion) + L" is installed"; v.message = L"Open it from the Start menu or its tray icon. Choose Open at login inside DisplayMind to start it with Windows. Your settings were kept."; v.check = L"Open DisplayMind"; v.checkOn = launchChecked; v.primary = L"Finish"; break;
		case PageId::error: v.title = L"Setup could not finish"; v.message = outcome.message; v.primary = L"Close"; v.warn = true; break;
		case PageId::busy: v.title = L"Setup can’t continue right now"; v.message = outcome.message; v.secondary = L"Close"; v.primary = L"Try again"; v.warn = true; break;
		case PageId::uninstall: v.title = L"Remove DisplayMind?"; v.message = L"This removes DisplayMind’s program files, its Start menu shortcut and its Open at login entry. Your presets, rules and settings in " + env.data.wstring() + L" are kept unless you choose otherwise."; v.check = L"Also delete my presets, rules and settings"; v.checkOn = deleteChecked; v.secondary = L"Cancel"; v.primary = L"Remove"; break;
		case PageId::uninstalling: v.title = L"Removing DisplayMind"; v.message = stepText; v.busy = true; v.percent = percent; break;
		case PageId::removed: v.title = L"DisplayMind was removed"; v.message = deleteChecked ? L"The program and your settings are gone." : L"Your presets and settings were kept in " + env.data.wstring() + L" in case you install DisplayMind again."; v.primary = L"Close"; break;
		}
		return v;
	}
	void go(PageId next) {
		page = next; view = make();
		SetWindowTextW(secondary, view.secondary.c_str()); SetWindowTextW(primary, view.primary.c_str()); SetWindowTextW(check, view.check.c_str());
		SendMessageW(check, BM_SETCHECK, view.checkOn ? BST_CHECKED : BST_UNCHECKED, 0);
		layout();
		if (view.busy) SetTimer(hwnd, ID_ANIMATE, 30, nullptr); else KillTimer(hwnd, ID_ANIMATE);
		InvalidateRect(hwnd, nullptr, FALSE);
		if (IsWindowVisible(hwnd) && IsWindowVisible(primary)) SetFocus(primary);
	}
	void layout() {
		HDC dc = GetDC(hwnd); Graphics g(dc); g.SetPageUnit(UnitPixel);
		const float width = 520, pad = 24, text = 96, textWidth = width - text - pad;
		float y = pad;
		float th = measureText(g, view.title, textWidth * dpi, 17 * dpi, true) / dpi, mh = measureText(g, view.message, textWidth * dpi, 13.5f * dpi) / dpi;
		titleRect = RectF(text, y, textWidth, th + 2); y += th + 8;
		messageRect = RectF(text, y, textWidth, mh + 2); y += mh + 12;
		if (license) {
			bool showLicense = page == PageId::welcome || page == PageId::upgrade;
			ShowWindow(license, showLicense ? SW_SHOW : SW_HIDE);
			if (showLicense) {
				y = std::max(y, pad + 68);
				SetWindowPos(license, nullptr, px(pad), px(y), px(width - 2 * pad), px(175), SWP_NOZORDER);
				y += 187;
			}
		}
		bool hasCheck = !view.check.empty();
		ShowWindow(check, hasCheck ? SW_SHOW : SW_HIDE);
		if (hasCheck) { SetWindowPos(check, nullptr, px(text), px(y), px(textWidth), px(26), SWP_NOZORDER); y += 34; }
		if (view.busy) { barRect = RectF(text, y + 4, textWidth, 6); y += 20; }
		float top = std::max(y + 8, pad + 64.0f), right = width - pad;
		bool buttons = !view.busy;
		auto place = [&](HWND b, const std::wstring& label, float w) { bool shown = buttons && !label.empty(); ShowWindow(b, shown ? SW_SHOW : SW_HIDE); if (shown) { right -= w; SetWindowPos(b, nullptr, px(right), px(top), px(w), px(34), SWP_NOZORDER); right -= 10; } };
		place(primary, view.primary, 120); place(secondary, view.secondary, 96);
		float client = buttons ? top + 34 + pad : top - 8 + pad;
		RECT frame{0, 0, px(width), px(client)}; AdjustWindowRectExForDpi(&frame, WS_CAPTION | WS_SYSMENU, FALSE, WS_EX_CONTROLPARENT, GetDpiForWindow(hwnd));
		SetWindowPos(hwnd, nullptr, 0, 0, frame.right - frame.left, frame.bottom - frame.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
		ReleaseDC(hwnd, dc);
	}
	void center() { RECT r{}, work{}; GetWindowRect(hwnd, &r); SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0); SetWindowPos(hwnd, nullptr, work.left + ((work.right - work.left) - (r.right - r.left)) / 2, work.top + ((work.bottom - work.top) - (r.bottom - r.top)) / 3, 0, 0, SWP_NOSIZE | SWP_NOZORDER); }
	void paint(HDC dc) {
		RECT client{}; GetClientRect(hwnd, &client); HDC memory = CreateCompatibleDC(dc); HBITMAP bitmap = CreateCompatibleBitmap(dc, client.right, client.bottom); auto old = SelectObject(memory, bitmap);
		{
			Graphics g(memory); g.SetSmoothingMode(SmoothingModeAntiAlias); g.SetTextRenderingHint(TextRenderingHintClearTypeGridFit); g.ScaleTransform(dpi, dpi);
			auto c = palette(dark); g.Clear(color(c.bg)); drawLogo(g, RectF(24, 24, 56, 56));
			drawText(g, view.title, titleRect, 17, c.text, true, false, true);
			drawText(g, view.message, messageRect, 13.5f, view.warn ? c.warning : c.secondary, false, false, true);
			if (view.busy) {
				rounded(g, barRect, c.button, c.button, 3);
				if (view.percent >= 0) rounded(g, RectF(barRect.X, barRect.Y, std::max(6.0f, barRect.Width * float(std::min(100, view.percent)) / 100.0f), barRect.Height), c.fill, c.fill, 3);
				else { float w = barRect.Width * 0.28f, x = barRect.X + (barRect.Width - w) * (0.5f - 0.5f * std::cos(animation)); rounded(g, RectF(x, barRect.Y, w, barRect.Height), c.fill, c.fill, 3); }
			}
		}
		BitBlt(dc, 0, 0, client.right, client.bottom, memory, 0, 0, SRCCOPY); SelectObject(memory, old); DeleteObject(bitmap); DeleteDC(memory);
	}
	void begin(bool removing) {
		bool ticked = SendMessageW(check, BM_GETCHECK, 0, 0) == BST_CHECKED;
		if (removing) { deleteChecked = ticked; launchChecked = false; } else launchChecked = ticked;
		options.launch = !removing && launchChecked; options.deleteData = deleteChecked;
		percent = 0; stepText = L"Starting…"; running = true; go(removing ? PageId::uninstalling : PageId::installing);
		if (worker.joinable()) worker.join();
		auto progress = [this](int p, const wchar_t* text) { PostMessageW(hwnd, WM_STEP, WPARAM(p), reinterpret_cast<LPARAM>(new std::wstring(text))); };
		worker = std::thread([this, removing, progress] {
			CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
			auto result = removing ? uninstall(options, env, progress) : install(options, env, progress);
			CoUninitialize();
			PostMessageW(hwnd, WM_FINISHED, WPARAM(result.code), reinterpret_cast<LPARAM>(new std::wstring(result.message)));
		});
	}
	void press(int id) {
		if (running) return;
		switch (page) {
		case PageId::welcome: case PageId::upgrade: if (id == ID_PRIMARY) begin(false); else PostMessageW(hwnd, WM_CLOSE, 0, 0); break;
		case PageId::uninstall: if (id == ID_PRIMARY) begin(true); else PostMessageW(hwnd, WM_CLOSE, 0, 0); break;
		case PageId::done: if (id == ID_PRIMARY) { if (SendMessageW(check, BM_GETCHECK, 0, 0) == BST_CHECKED) startApp(env, false); PostMessageW(hwnd, WM_CLOSE, 0, 0); } break;
		case PageId::busy: if (id == ID_PRIMARY) { auto block = blockMessage(env); if (block.empty()) go(startPage()); else { outcome.message = block; go(PageId::busy); } } else PostMessageW(hwnd, WM_CLOSE, 0, 0); break;
		default: PostMessageW(hwnd, WM_CLOSE, 0, 0); break;
		}
	}
	static LRESULT CALLBACK procedure(HWND w, UINT m, WPARAM a, LPARAM b) {
		auto self = reinterpret_cast<Wizard*>(GetWindowLongPtrW(w, GWLP_USERDATA));
		if (m == WM_NCCREATE) { self = static_cast<Wizard*>(reinterpret_cast<CREATESTRUCTW*>(b)->lpCreateParams); SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self)); }
		if (!self) return DefWindowProcW(w, m, a, b);
		switch (m) {
		case WM_ERASEBKGND: return 1;
		case WM_PAINT: { PAINTSTRUCT ps{}; HDC dc = BeginPaint(w, &ps); self->paint(dc); EndPaint(w, &ps); return 0; }
		case WM_TIMER: self->animation += 0.09f; InvalidateRect(w, nullptr, FALSE); return 0;
		case WM_DRAWITEM: { auto item = reinterpret_cast<DRAWITEMSTRUCT*>(b); wchar_t text[128]{}; GetWindowTextW(item->hwndItem, text, 128); drawButton(item, palette(self->dark), item->CtlID == ID_PRIMARY, self->dpi, text); return TRUE; }
		case WM_CTLCOLORSTATIC: case WM_CTLCOLORBTN: { auto c = palette(self->dark); HDC dc = reinterpret_cast<HDC>(a); SetTextColor(dc, c.text); SetBkColor(dc, c.bg); return reinterpret_cast<LRESULT>(self->background); }
		case WM_COMMAND: if (LOWORD(a) == ID_PRIMARY || LOWORD(a) == ID_SECONDARY) self->press(LOWORD(a)); else if (LOWORD(a) == IDCANCEL && !self->running) PostMessageW(w, WM_CLOSE, 0, 0); return 0;
		case WM_STEP: { std::unique_ptr<std::wstring> text(reinterpret_cast<std::wstring*>(b)); self->percent = int(a); self->stepText = *text; self->view.message = *text; self->view.percent = int(a); self->layout(); InvalidateRect(w, nullptr, FALSE); return 0; }
		case WM_FINISHED: {
			std::unique_ptr<std::wstring> text(reinterpret_cast<std::wstring*>(b)); self->running = false; if (self->worker.joinable()) self->worker.join();
			self->outcome = {int(a), *text};
			bool removing = self->page == PageId::uninstalling;
			if (a == kOk) self->go(removing ? PageId::removed : PageId::done);
			else if (a == kBlocked || a == kBusy) self->go(PageId::busy);
			else self->go(PageId::error);
			return 0;
		}
		case WM_CLOSE: if (self->running) return 0; DestroyWindow(w); return 0;
		case WM_DESTROY: PostQuitMessage(0); return 0;
		case WM_DPICHANGED: self->dpi = HIWORD(a) / 96.0f; self->theme(); self->layout(); return 0;
		case WM_SETTINGCHANGE: if (!self->options.forceTheme) { self->dark = systemDark(); self->theme(); InvalidateRect(w, nullptr, TRUE); } return 0;
		}
		return DefWindowProcW(w, m, a, b);
	}
};

Options parse(const std::wstring& commandLine) {
	Options o; int count = 0; auto argv = CommandLineToArgvW(commandLine.c_str(), &count);
	for (int i = 1; i < count; ++i) {
		std::wstring a = argv[i], l = lowerCase(a);
		if (l == L"/s" || l == L"/silent" || l == L"/quiet") o.silent = true;
		else if (l == L"/uninstall") o.uninstall = true;
		else if (l == L"/deletedata") o.deleteData = true;
		else if (l == L"/update") o.update = true;
		else if (l == L"/relaunch") o.relaunch = true;
		else if (l == L"/launch") o.launch = true;
		else if (l.rfind(L"/testroot=", 0) == 0) o.testRoot = a.substr(10);
		else if (l == L"--preview" && i + 1 < count) { o.preview = true; o.previewPage = argv[++i]; }
		else if (l == L"--dark") { o.dark = true; o.forceTheme = true; }
		else if (l == L"--light") { o.dark = false; o.forceTheme = true; }
		else if (l == L"--render" && i + 1 < count) o.renderTo = argv[++i];
	}
	LocalFree(argv); return o;
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, LPWSTR, int) {
	SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
	HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
	Gdiplus::GdiplusStartupInput input; ULONG_PTR token = 0; Gdiplus::GdiplusStartup(&token, &input, nullptr);
	int result = kFailed; bool quiet = false;
	try {
		auto options = parse(GetCommandLineW()); quiet = options.silent;
		auto env = environmentFor(options);
		int handed = 0;
		if (options.uninstall && !options.preview && handOver(env, handed)) {
			Gdiplus::GdiplusShutdown(token); if (SUCCEEDED(com)) CoUninitialize();
			return handed;
		}
		dm::kit::SuiteFonts fonts(instance);
		auto progress = [&](int, const wchar_t* text) { logLine(env, text); };
		if (options.preview) {
			if (options.renderTo.empty()) throw problem(L"Pass --render <png> with --preview.");
			Wizard wizard(instance, options, env);
			static const std::pair<const wchar_t*, PageId> pages[] = {{L"welcome", PageId::welcome}, {L"upgrade", PageId::upgrade}, {L"installing", PageId::installing}, {L"done", PageId::done}, {L"error", PageId::error}, {L"busy", PageId::busy}, {L"uninstall", PageId::uninstall}, {L"uninstalling", PageId::uninstalling}, {L"removed", PageId::removed}};
			PageId id = PageId::welcome; bool found = false; for (const auto& entry : pages) if (options.previewPage == entry.first) { id = entry.second; found = true; }
			if (!found) throw problem(L"Unknown setup page: " + options.previewPage);
			wizard.env.install = L"C:\\Users\\Sean\\AppData\\Local\\Programs\\DisplayMind"; wizard.env.data = L"C:\\Users\\Sean\\AppData\\Local\\DisplayMind";
			wizard.installedVersion = id == PageId::upgrade || id == PageId::installing ? L"0.3.0" : L"";
			wizard.percent = 58; wizard.stepText = id == PageId::uninstalling ? L"Removing program files…" : L"Replacing the installed version…";
			wizard.outcome.message = id == PageId::busy ? L"A display change is waiting to be kept or reverted. Keep or revert it, then install the update." : L"The installed DisplayMind failed its self-check.\n\nThe previous DisplayMind, if any, was put back.";
			wizard.animation = 1.2f; wizard.go(id);
			SetWindowPos(wizard.hwnd, nullptr, -30000, -30000, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
			KillTimer(wizard.hwnd, ID_ANIMATE); UpdateWindow(wizard.hwnd); for (HWND c : {wizard.secondary, wizard.primary, wizard.check, wizard.license}) if (c) UpdateWindow(c);
			if (id == PageId::welcome || id == PageId::upgrade) {
				if (!IsWindowVisible(wizard.license) || GetWindowTextLengthW(wizard.license) != int(licenseText().size()))
					throw problem(L"Setup preview is missing the license or notices.");
			}
			savePng(wizard.hwnd, options.renderTo); result = kOk;
		} else if (options.silent) {
			logLine(env, std::wstring(options.uninstall ? L"Uninstall " : L"Install ") + kVersion);
			auto outcome = options.uninstall ? uninstall(options, env, progress) : install(options, env, progress);
			if (outcome.code != kOk) logLine(env, L"Failed: " + outcome.message);
			if (options.uninstall) deleteSelfLater(env);
			result = outcome.code;
		} else {
			Wizard wizard(instance, options, env);
			if (auto block = blockMessage(env); !block.empty()) { wizard.outcome.message = block; wizard.go(PageId::busy); }
			else wizard.go(wizard.startPage());
			wizard.center(); ShowWindow(wizard.hwnd, SW_SHOWNORMAL); SetForegroundWindow(wizard.hwnd);
			MSG msg{};
			while (GetMessageW(&msg, nullptr, 0, 0) > 0) { if (!IsDialogMessageW(wizard.hwnd, &msg)) { TranslateMessage(&msg); DispatchMessageW(&msg); } }
			if (options.uninstall) deleteSelfLater(env);
			result = wizard.outcome.code;
		}
	} catch (const std::exception& e) {
		if (quiet) { Environment fallback; wchar_t temp[MAX_PATH * 2]{}; GetTempPathW(MAX_PATH * 2, temp); fallback.log = fs::path(temp) / L"DisplayMind-Setup.log"; logLine(fallback, L"Failed: " + fromUtf8(e.what())); }
		else MessageBoxW(nullptr, fromUtf8(e.what()).c_str(), L"DisplayMind setup", MB_OK | MB_ICONERROR);
		result = kFailed;
	}
	Gdiplus::GdiplusShutdown(token); if (SUCCEEDED(com)) CoUninitialize();
	return result;
}
