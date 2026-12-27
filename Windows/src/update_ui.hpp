#pragma once
#include "update.hpp"

namespace dm {
// The update offer, its progress and its outcome in one small native window, driven by an UpdateChecker.
class UpdateDialog;
class UpdateController {
public:
	struct Hooks {
		std::function<void(const std::wstring& title, const std::wstring& message)> notify; // tray balloon, main thread
		std::function<void()> quit;                                                          // the setup program started
	};
	UpdateController(HINSTANCE instance, HWND main, fs::path dataFolder, bool dark, bool forcedTheme, UINT changedMessage, Hooks hooks);
	~UpdateController();
	void start();                 // quiet check now; the owner calls tick() every few minutes, which checks once a day
	void tick();
	void checkFromMenu();         // manual: shows the window with the result
	void showAvailable();         // the tray/menu "Install DisplayMind x.y.z…" entry
	void changed();               // main thread, on the changed message
	void setDark(bool dark);
	void setAutomatic(bool enabled) { automatic = enabled; }
	bool translate(MSG* message); // keyboard navigation inside the window
	UpdateState state() const { return checker->state(); }
private:
	HINSTANCE instance;
	HWND main;
	UINT changedMessage;
	Hooks hooks;
	bool automatic = true, quitRequested = false, dark, forced;
	std::shared_ptr<UpdateChecker> checker;
	std::unique_ptr<UpdateDialog> dialog;
	std::mutex announceMutex;
	std::optional<ReleaseUpdate> announced;
	void ensureDialog();
	void spawnCheck(bool manual);
};
/** For the self-test: whether the update window shows a scroll bar beside each of these release notes, set one after another. */
std::vector<bool> updateNotesScroll(HINSTANCE instance, const std::vector<std::string>& notes);
// --render-preview <png> --update-dialog <state> [--light|--dark]; states: checking current available installing verifying relaunching failed limited unreachable
void renderUpdatePreview(HINSTANCE instance, const std::string& state, bool dark, const fs::path& png);
}
