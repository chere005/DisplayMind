#pragma once
#include <chrono>
#include <filesystem>
#include <string>
#include <system_error>

namespace dm {
// The rule tools/install.ps1 always applied, shared by the updater and the installer: never replace the app while a
// display change waits for Keep/Revert (pending-change.json) or a restore ran within the last three minutes
// (restoring-*.json). Returns an empty string when it is safe, otherwise the sentence to show.
inline std::string recoveryBlock(const std::filesystem::path& data, std::filesystem::file_time_type now = std::filesystem::file_time_type::clock::now()) {
	namespace fs = std::filesystem;
	std::error_code ec;
	if (data.empty() || !fs::is_directory(data, ec)) return {};
	if (fs::exists(data / L"pending-change.json", ec)) return "A display change is waiting to be kept or reverted. Keep or revert it, then install the update.";
	for (fs::directory_iterator it(data, ec), end; !ec && it != end; it.increment(ec)) {
		auto name = it->path().filename().wstring();
		if (name.rfind(L"restoring-", 0) != 0 || it->path().extension() != L".json") continue;
		std::error_code stat;
		auto written = fs::last_write_time(it->path(), stat);
		if (stat || now - written < std::chrono::minutes(3)) return "DisplayMind is restoring a display layout. Install the update when it has finished.";
	}
	return {};
}
}
