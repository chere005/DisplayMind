#pragma once
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <filesystem>
#include <memory>
#include <span>
#include "core.hpp"

namespace dm {
namespace fs = std::filesystem;
std::wstring wide(const std::string& text);
std::string narrow(const std::wstring& text);
std::string systemError(DWORD code);
void checkWin(LONG result, const char* operation);
int64_t utcMillis();
fs::path executable();
fs::path dataFolder();
std::string readText(const fs::path& path);
void atomicWrite(const fs::path& path, const std::string& text);
Settings loadSettings(const fs::path& folder);
void saveSettings(const fs::path& folder, const Settings& settings);
void startProcess(const fs::path& program, const std::vector<std::wstring>& args, bool detached = true);
std::wstring quoteArg(const std::wstring& argument);
bool loginEnabled();
void setLoginEnabled(bool enabled);
class Mutex {
	HANDLE handle = nullptr;
public:
	explicit Mutex(const std::wstring& name, DWORD timeout = 10000);
	~Mutex();
	Mutex(const Mutex&) = delete;
	Mutex& operator=(const Mutex&) = delete;
};
struct Route {
	DISPLAYCONFIG_PATH_INFO path{};
	std::string id;
	std::wstring gdi;
};
struct DisplayPlan {
	std::vector<DISPLAYCONFIG_PATH_INFO> paths;
	std::vector<DISPLAYCONFIG_MODE_INFO> modes;
	std::vector<std::string> ids; // display id of each path
};
// An exact refresh rational, as DisplayConfig reports and accepts it.
struct Rate {
	int numerator = 0, denominator = 0;
	double hz() const { return denominator > 0 ? double(numerator) / denominator : 0; }
	bool valid() const { return numerator > 0 && denominator > 0; }
	bool operator==(const Rate&) const = default;
};
// Each target asks for its own saved refresh (clone targets included); resolution comes from the root source.
// driverRefresh asks for 0/0 with unspecified scan-line order so the driver picks a timing it accepts.
// refresh overrides the rate asked for per display id; an invalid (0/0) override lets the driver pick for that target.
DisplayPlan planLayout(const std::vector<Display>& layout, const Hardware& current, const std::vector<Route>& routes, bool restore, bool driverRefresh = false, const std::map<std::string, Rate>* refresh = nullptr);
// Exact rationals to try for a target whose saved rate is `saved` (wantedHz when it is 0/0), in order: the saved
// rational, rates seen on this target within 1 Hz (closest first), the current rate within 1 Hz, N/1, N*1000/1001.
// Invalid rates are dropped and equal values (144/1 and 144000/1000) kept once.
std::vector<Rate> refreshCandidates(Rate saved, double wantedHz, const std::vector<Rate>& observed, Rate current);
// Exact timings DisplayMind has seen each display run at, keyed by display id and rounded Hz, persisted as
// timings.json in the data folder. A missing, corrupt or newer file is ignored; reading never throws.
class TimingCache {
public:
	std::map<std::pair<std::string, int>, Rate> entries;
	bool writable = true; // false when the file on disk is from a newer version
	static constexpr size_t limit = 256;
	bool observe(const std::string& id, Rate rate);
	std::vector<Rate> around(const std::string& id, double hz) const;
	std::string encode() const;
	static TimingCache decode(const std::string& text) noexcept;
	static TimingCache load(const fs::path& file) noexcept;
	bool save(const fs::path& file) const noexcept;
};
// A display whose mode Windows did not take from the topology change. Mirror and clone-root (shared) displays share
// one GDI source, so their refresh is corrected through the display configuration rather than ChangeDisplaySettingsEx.
struct ModeCorrection {
	std::string id, name;
	bool mirror = false, shared = false, size = false, refresh = false;
	int width = 0, height = 0, x = 0, y = 0, actualWidth = 0, actualHeight = 0;
	double wantedHz = 0, actualHz = 0;
	Mode wanted;
};
std::vector<ModeCorrection> modeCorrections(const std::vector<Display>& wanted, const std::vector<Display>& actual);
int nearestFrequency(const std::vector<int>& available, double wanted);
std::string hzText(double hz);
std::string dispChangeName(LONG code);
std::string keptModeError(const ModeCorrection& correction);
MonitorIdentity monitorIdentity(std::span<const BYTE> edid, const std::string& name);
class WindowsBackend : public Backend {
	fs::path timingsFile;
	TimingCache timings;
public:
	// folder holds timings.json; an empty folder keeps observed timings in memory only (read-only diagnostics).
	explicit WindowsBackend(const fs::path& folder = {});
	Hardware read() override;
	std::vector<Display> readLayout() override;
	void apply(const std::vector<Display>& layout, bool restore = false, ApplyStrategy strategy = ApplyStrategy::saved) override;
	std::string setAudio(const Audio& selection, bool protectBluetooth = true) override;
	std::string restoreAudio(const Audio& selection, const std::vector<Audio>& roles) override;
	void connect(const std::string& receiver, const std::string& display) override;
	void disconnect(const std::string& receiver, const std::string& display) override;
};
// CoreAudio notifications are posted to the UI; callbacks never mutate settings.
class AudioWatcher {
	struct Impl;
	std::unique_ptr<Impl> impl;
public:
	AudioWatcher(HWND target, UINT message);
	~AudioWatcher();
};
void openCastFlyout();
Json diagnostics(Backend& backend);
}
