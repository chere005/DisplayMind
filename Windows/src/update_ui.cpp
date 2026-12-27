#include "update_ui.hpp"
#include "ui_kit.hpp"
#include <commctrl.h>
#include <uxtheme.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <thread>

namespace dm {
using namespace kit;
namespace {
constexpr int ID_LATER = 901, ID_PRIMARY = 902, ID_NOTES = 903;
constexpr UINT_PTR ID_ANIMATE = 1;
constexpr float kWidth = 520, kPad = 24, kText = 96;

struct Page { std::wstring title, message; bool busy = false, notes = false; double progress = -1; std::wstring later, primary; };

std::wstring clockText(int64_t millis) {
	FILETIME ft{}; ULARGE_INTEGER t{}; t.QuadPart = uint64_t(millis) * 10000 + 116444736000000000ULL; ft.dwLowDateTime = t.LowPart; ft.dwHighDateTime = t.HighPart;
	FILETIME local{}; SYSTEMTIME st{}; FileTimeToLocalFileTime(&ft, &local); FileTimeToSystemTime(&local, &st);
	wchar_t text[64]{}; GetTimeFormatEx(LOCALE_NAME_USER_DEFAULT, TIME_NOSECONDS, &st, nullptr, text, 64); return text;
}
Page pageFor(const UpdateState& s, const std::string& installed) {
	auto have = wide(installed);
	Page p;
	switch (s.phase) {
	case UpdatePhase::idle: p.title = L"DisplayMind " + have; p.message = L"Choose Check for updates in the DisplayMind menu to look for a newer release."; p.primary = L"OK"; break;
	case UpdatePhase::checking: p.title = L"Checking for updates…"; p.message = L"Looking for a newer release of DisplayMind on GitHub."; p.busy = true; break;
	case UpdatePhase::current: p.title = L"DisplayMind is up to date"; p.message = L"You’re running DisplayMind " + have + L", the newest release."; p.primary = L"OK"; break;
	case UpdatePhase::available: {
		auto v = wide(s.update ? s.update->version : "");
		p.title = L"DisplayMind " + v + L" is available";
		p.message = L"You have " + have + L". DisplayMind downloads the installer, checks it against the checksum published with the release, installs it for your account without administrator rights, then reopens. Your presets and rules stay as they are.";
		p.notes = s.update && !s.update->notes.empty(); p.later = L"Later"; p.primary = L"Install and relaunch"; break;
	}
	case UpdatePhase::installing: {
		auto v = wide(s.update ? s.update->version : "");
		p.title = L"Installing DisplayMind " + v; p.busy = true; p.progress = s.step == InstallStep::downloading ? s.progress : -1;
		p.message = s.step == InstallStep::downloading ? L"Downloading the installer…" : s.step == InstallStep::verifying ? L"Checking the checksum and version…" : L"Starting the installer…"; break;
	}
	case UpdatePhase::relaunching: p.title = L"Reopening DisplayMind " + wide(s.update ? s.update->version : "") + L"…"; p.message = L"The installer is running. DisplayMind quits and opens again when it finishes."; p.busy = true; break;
	case UpdatePhase::failed: p.title = L"The update was not installed"; p.message = wide(s.message) + L"\n\nDisplayMind " + have + L" is unchanged."; p.later = s.update ? L"Download in browser" : L""; p.primary = L"OK"; break;
	case UpdatePhase::limited: p.title = L"Can’t check for updates right now"; p.message = L"GitHub is limiting update checks from this network. Try again after " + clockText(s.until) + L"."; p.primary = L"OK"; break;
	case UpdatePhase::unreachable: p.title = L"Couldn’t check for updates"; p.message = L"DisplayMind couldn’t read the latest release from GitHub. Check your connection and try again."; p.primary = L"OK"; break;
	}
	return p;
}
}

class UpdateDialog {
public:
	HWND hwnd = nullptr, later = nullptr, primary = nullptr, notes = nullptr;
	HINSTANCE instance;
	bool dark, forced;
	float dpi = 1, animation = 0;
	UpdateState state;
	std::string installed;
	Page page;
	HBRUSH cardBrush = nullptr;
	HFONT font = nullptr;
	std::function<void()> onLater, onPrimary, onClose;
	UpdateDialog(HINSTANCE i, bool useDark, bool forceTheme, std::string installedVersion) : instance(i), dark(useDark), forced(forceTheme), installed(std::move(installedVersion)) {
		WNDCLASSEXW wc{sizeof(wc)}; wc.lpfnWndProc = procedure; wc.hInstance = instance; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = L"DisplayMind.Update"; wc.hIcon = static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(101), IMAGE_ICON, 32, 32, LR_DEFAULTCOLOR));
		RegisterClassExW(&wc);
		hwnd = CreateWindowExW(WS_EX_CONTROLPARENT, L"DisplayMind.Update", L"DisplayMind update", WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, 600, 300, nullptr, nullptr, instance, this);
		if (!hwnd) throw std::runtime_error("Cannot create the update window");
		SendMessageW(hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(wc.hIcon));
		dpi = GetDpiForWindow(hwnd) / 96.0f;
		later = CreateWindowExW(0, L"BUTTON", L"", WS_CHILD | BS_OWNERDRAW | WS_TABSTOP, 0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(ID_LATER)), instance, nullptr);
		primary = CreateWindowExW(0, L"BUTTON", L"", WS_CHILD | BS_OWNERDRAW | WS_TABSTOP, 0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(ID_PRIMARY)), instance, nullptr);
		notes = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_TABSTOP | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL | WS_VSCROLL, 0, 0, 10, 10, hwnd, reinterpret_cast<HMENU>(INT_PTR(ID_NOTES)), instance, nullptr);
		theme();
	}
	~UpdateDialog() { if (hwnd) DestroyWindow(hwnd); if (cardBrush) DeleteObject(cardBrush); if (font) DeleteObject(font); }
	int px(float v) const { return int(std::lround(v * dpi)); }
	void theme() {
		BOOL immersive = dark; DwmSetWindowAttribute(hwnd, 20, &immersive, sizeof(immersive));
		if (cardBrush) DeleteObject(cardBrush);
		cardBrush = CreateSolidBrush(palette(dark).card);
		if (!font) font = CreateFontW(-px(13), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Source Sans 3");
		SendMessageW(notes, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
		SetWindowTheme(notes, dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
	}
	bool visible() const { return IsWindowVisible(hwnd) != FALSE; }
	void set(const UpdateState& next) {
		state = next; page = pageFor(state, installed);
		SetWindowTextW(later, page.later.c_str()); SetWindowTextW(primary, page.primary.c_str());
		if (page.notes) { std::wstring text = wide(state.update->notes); std::wstring crlf; for (wchar_t c : text) { if (c == L'\n') crlf += L'\r'; crlf += c; } SetWindowTextW(notes, crlf.c_str()); }
		layout();
		if (page.busy) SetTimer(hwnd, ID_ANIMATE, 30, nullptr); else KillTimer(hwnd, ID_ANIMATE);
		InvalidateRect(hwnd, nullptr, FALSE);
	}
	void layout() {
		HDC dc = GetDC(hwnd); Graphics g(dc); g.SetPageUnit(UnitPixel);
		float textWidth = kWidth - kText - kPad, y = kPad;
		float titleHeight = measureText(g, page.title, textWidth * dpi, 17 * dpi, true) / dpi;
		float messageHeight = measureText(g, page.message, textWidth * dpi, 13.5f * dpi) / dpi;
		titleRect = RectF(kText, y, textWidth, titleHeight + 2); y += titleHeight + 8;
		messageRect = RectF(kText, y, textWidth, messageHeight + 2); y += messageHeight + 10;
		if (page.notes) {
			notesLabel = RectF(kText, y + 6, textWidth, 18); y += 28;
			notesCard = RectF(kText, y, textWidth, 132); y += 132 + 8;
			SetWindowPos(notes, nullptr, px(kText + 10), px(notesCard.Y + 8), px(textWidth - 20), px(notesCard.Height - 16), SWP_NOZORDER);
			fitNotes();
		}
		ShowWindow(notes, page.notes ? SW_SHOW : SW_HIDE);
		if (page.busy) { barRect = RectF(kText, y + 6, textWidth, 6); y += 22; }
		float buttonTop = std::max(y + 10, kPad + 64.0f);
		bool buttons = !page.busy;
		float right = kWidth - kPad;
		auto place = [&](HWND button, const std::wstring& text, float width) {
			bool shown = buttons && !text.empty();
			ShowWindow(button, shown ? SW_SHOW : SW_HIDE);
			if (shown) { right -= width; SetWindowPos(button, nullptr, px(right), px(buttonTop), px(width), px(34), SWP_NOZORDER); right -= 10; }
		};
		place(primary, page.primary, page.primary.size() > 12 ? 170.0f : 96.0f);
		place(later, page.later, page.later.size() > 10 ? 170.0f : 96.0f);
		float clientHeight = buttons ? buttonTop + 34 + kPad : buttonTop - 6 + kPad;
		RECT frame{0, 0, px(kWidth), px(clientHeight)};
		AdjustWindowRectExForDpi(&frame, WS_CAPTION | WS_SYSMENU, FALSE, WS_EX_CONTROLPARENT, GetDpiForWindow(hwnd));
		SetWindowPos(hwnd, nullptr, 0, 0, frame.right - frame.left, frame.bottom - frame.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
		height = clientHeight;
		ReleaseDC(hwnd, dc);
	}
	/** A text field greys its scroll bar when the text fits instead of hiding it, so the notes show theirs only when they need it. */
	void fitNotes() {
		ShowScrollBar(notes, SB_VERT, FALSE); // measured at the full width; a bar only wraps the text into more lines
		HDC dc = GetDC(notes); auto old = SelectObject(dc, font); TEXTMETRICW metrics{}; GetTextMetricsW(dc, &metrics); SelectObject(dc, old); ReleaseDC(notes, dc);
		RECT room{}; SendMessageW(notes, EM_GETRECT, 0, reinterpret_cast<LPARAM>(&room));
		if (int(SendMessageW(notes, EM_GETLINECOUNT, 0, 0)) * metrics.tmHeight > room.bottom - room.top) ShowScrollBar(notes, SB_VERT, TRUE);
	}
	bool notesScroll() const { return (GetWindowLongPtrW(notes, GWL_STYLE) & WS_VSCROLL) != 0; }
	void show() {
		if (!visible()) {
			RECT r{}; GetWindowRect(hwnd, &r); RECT work{}; SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
			SetWindowPos(hwnd, nullptr, work.left + ((work.right - work.left) - (r.right - r.left)) / 2, work.top + ((work.bottom - work.top) - (r.bottom - r.top)) / 3, 0, 0, SWP_NOSIZE | SWP_NOZORDER);
		}
		ShowWindow(hwnd, SW_SHOWNORMAL); SetForegroundWindow(hwnd);
		SetFocus(IsWindowVisible(primary) ? primary : hwnd);
	}
	void hide() { ShowWindow(hwnd, SW_HIDE); }
	void paint(HDC dc) {
		RECT client{}; GetClientRect(hwnd, &client); HDC memory = CreateCompatibleDC(dc); HBITMAP bitmap = CreateCompatibleBitmap(dc, client.right, client.bottom); auto old = SelectObject(memory, bitmap);
		{
			Graphics g(memory); g.SetSmoothingMode(SmoothingModeAntiAlias); g.SetTextRenderingHint(TextRenderingHintClearTypeGridFit); g.ScaleTransform(dpi, dpi);
			auto c = palette(dark); g.Clear(color(c.bg));
			drawLogo(g, RectF(kPad, kPad, 56, 56));
			drawText(g, page.title, titleRect, 17, c.text, true, false, true);
			drawText(g, page.message, messageRect, 13.5f, state.phase == UpdatePhase::failed ? c.warning : c.secondary, false, false, true);
			if (page.notes) {
				drawText(g, L"WHAT’S NEW", notesLabel, 11, c.secondary, true);
				rounded(g, notesCard, c.card, c.border, 8);
			}
			if (page.busy) {
				rounded(g, barRect, c.button, c.button, 3);
				if (page.progress >= 0) rounded(g, RectF(barRect.X, barRect.Y, std::max(6.0f, barRect.Width * float(std::min(1.0, page.progress))), barRect.Height), c.fill, c.fill, 3);
				else { float w = barRect.Width * 0.28f, x = barRect.X + (barRect.Width - w) * (0.5f - 0.5f * std::cos(animation)); rounded(g, RectF(x, barRect.Y, w, barRect.Height), c.fill, c.fill, 3); }
			}
		}
		BitBlt(dc, 0, 0, client.right, client.bottom, memory, 0, 0, SRCCOPY); SelectObject(memory, old); DeleteObject(bitmap); DeleteDC(memory);
	}
	RectF titleRect, messageRect, notesLabel, notesCard, barRect;
	float height = 0;
	static LRESULT CALLBACK procedure(HWND w, UINT m, WPARAM a, LPARAM b) {
		auto self = reinterpret_cast<UpdateDialog*>(GetWindowLongPtrW(w, GWLP_USERDATA));
		if (m == WM_NCCREATE) { self = static_cast<UpdateDialog*>(reinterpret_cast<CREATESTRUCTW*>(b)->lpCreateParams); SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self)); }
		if (!self) return DefWindowProcW(w, m, a, b);
		switch (m) {
		case WM_ERASEBKGND: return 1;
		case WM_PAINT: { PAINTSTRUCT ps{}; HDC dc = BeginPaint(w, &ps); self->paint(dc); EndPaint(w, &ps); return 0; }
		case WM_TIMER: self->animation += 0.09f; InvalidateRect(w, nullptr, FALSE); return 0;
		case WM_DRAWITEM: {
			auto item = reinterpret_cast<DRAWITEMSTRUCT*>(b);
			wchar_t text[128]{}; GetWindowTextW(item->hwndItem, text, 128);
			drawButton(item, palette(self->dark), item->CtlID == ID_PRIMARY, self->dpi, text); return TRUE;
		}
		case WM_CTLCOLORSTATIC: case WM_CTLCOLOREDIT: {
			auto c = palette(self->dark); HDC dc = reinterpret_cast<HDC>(a); SetTextColor(dc, c.text); SetBkColor(dc, c.card); return reinterpret_cast<LRESULT>(self->cardBrush);
		}
		case WM_COMMAND:
			if (LOWORD(a) == ID_LATER && self->onLater) self->onLater();
			else if (LOWORD(a) == ID_PRIMARY && self->onPrimary) self->onPrimary();
			else if (LOWORD(a) == IDCANCEL && self->onClose) self->onClose();
			return 0;
		case WM_CLOSE: if (self->onClose) self->onClose(); else self->hide(); return 0;
		case WM_SETTINGCHANGE: if (!self->forced) { self->dark = systemDark(); self->theme(); InvalidateRect(w, nullptr, TRUE); for (HWND c : {self->later, self->primary, self->notes}) InvalidateRect(c, nullptr, TRUE); } return 0;
		case WM_DPICHANGED: self->dpi = HIWORD(a) / 96.0f; self->layout(); return 0;
		}
		return DefWindowProcW(w, m, a, b);
	}
};

UpdateController::UpdateController(HINSTANCE i, HWND mainWindow, fs::path dataFolder, bool useDark, bool forcedTheme, UINT message, Hooks h)
	: instance(i), main(mainWindow), changedMessage(message), hooks(std::move(h)), dark(useDark), forced(forcedTheme) {
	UpdateConfig config;
	config.dataFolder = std::move(dataFolder);
	wchar_t root[1024]{};
	if (auto n = GetEnvironmentVariableW(L"DISPLAYMIND_SETUP_TESTROOT", root, 1024); n && n < 1024) { // test-only: the setup program works inside this folder
		config.installDirectory = fs::path(root) / L"App";
		config.setupArguments.push_back(L"/TESTROOT=" + std::wstring(root));
	}
	config.changed = [window = main, message] { PostMessageW(window, message, 0, 0); };
	config.announce = [this](const ReleaseUpdate& update) { { std::lock_guard<std::mutex> lock(announceMutex); announced = update; } PostMessageW(main, changedMessage, 0, 0); };
	checker = std::make_shared<UpdateChecker>(std::move(config));
}
UpdateController::~UpdateController() = default;
void UpdateController::ensureDialog() {
	if (dialog) return;
	dialog = std::make_unique<UpdateDialog>(instance, dark, forced, checker->configuration().installedVersion);
	auto dismiss = [this] { checker->dismiss(); checker->setPresenting(false); dialog->hide(); };
	dialog->onClose = dismiss;
	dialog->onLater = [this, dismiss] {
		auto s = checker->state();
		if (s.phase == UpdatePhase::failed && s.update) { ShellExecuteW(main, L"open", s.update->downloadUrl.c_str(), nullptr, nullptr, SW_SHOWNORMAL); }
		dismiss();
	};
	dialog->onPrimary = [this, dismiss] {
		if (checker->state().phase == UpdatePhase::available) { auto shared = checker; std::thread([shared] { shared->install(); }).detach(); }
		else dismiss();
	};
}
void UpdateController::spawnCheck(bool manual) { auto shared = checker; std::thread([shared, manual] { shared->check(manual); }).detach(); }
void UpdateController::start() { if (automatic) spawnCheck(false); }
void UpdateController::tick() { if (automatic && checker->due()) spawnCheck(false); }
void UpdateController::checkFromMenu() {
	ensureDialog();
	checker->setPresenting(true);
	spawnCheck(true);
	dialog->set(checker->state()); dialog->show();
}
void UpdateController::showAvailable() {
	if (!checker->state().available) return checkFromMenu();
	ensureDialog(); checker->setPresenting(true); checker->showAvailable();
	dialog->set(checker->state()); dialog->show();
}
void UpdateController::changed() {
	std::optional<ReleaseUpdate> news;
	{ std::lock_guard<std::mutex> lock(announceMutex); news.swap(announced); }
	if (news && hooks.notify) hooks.notify(L"DisplayMind " + wide(news->version) + L" is available", L"Choose Install DisplayMind " + wide(news->version) + L" in the DisplayMind menu.");
	auto s = checker->state();
	if (dialog && dialog->visible()) { dialog->set(s); }
	if (s.phase == UpdatePhase::relaunching && !quitRequested) { quitRequested = true; if (hooks.quit) hooks.quit(); }
}
void UpdateController::setDark(bool value) { dark = value; if (dialog) { dialog->dark = value; dialog->theme(); InvalidateRect(dialog->hwnd, nullptr, TRUE); } }
bool UpdateController::translate(MSG* message) { return dialog && dialog->visible() && IsDialogMessageW(dialog->hwnd, message); }

std::vector<bool> updateNotesScroll(HINSTANCE instance, const std::vector<std::string>& notes) {
	UpdateDialog dialog(instance, false, true, DM_VERSION_STRING); std::vector<bool> shown;
	for (const auto& text : notes) {
		UpdateState s; s.phase = UpdatePhase::available; s.update = ReleaseUpdate::preview(); s.update->notes = text;
		dialog.set(s); shown.push_back(dialog.notesScroll());
	}
	return shown;
}

void renderUpdatePreview(HINSTANCE instance, const std::string& name, bool dark, const fs::path& png) {
	UpdateState s;
	auto offer = ReleaseUpdate::preview();
	offer.notes = "Adds a per-folder Show in tray menu toggle.\n\xE2\x80\xA2 Tray menu grouped by preset folder\n\xE2\x80\xA2 Faster display detection after a dock change\n\xE2\x80\xA2 Fixes the Revert countdown when the window is hidden\n\xE2\x80\xA2 Setup now keeps your Start menu shortcut";
	s.update = offer;
	if (name == "checking") s.phase = UpdatePhase::checking;
	else if (name == "current") s.phase = UpdatePhase::current;
	else if (name == "available") s.phase = UpdatePhase::available;
	else if (name == "installing") { s.phase = UpdatePhase::installing; s.step = InstallStep::downloading; s.progress = 0.42; }
	else if (name == "verifying") { s.phase = UpdatePhase::installing; s.step = InstallStep::verifying; }
	else if (name == "relaunching") s.phase = UpdatePhase::relaunching;
	else if (name == "failed") { s.phase = UpdatePhase::failed; s.message = "A display change is waiting to be kept or reverted. Keep or revert it, then install the update."; }
	else if (name == "limited") { s.phase = UpdatePhase::limited; s.until = utcMillis() + 55 * 60 * 1000; }
	else if (name == "unreachable") s.phase = UpdatePhase::unreachable;
	else throw std::runtime_error("Unknown update dialog state: " + name);
	UpdateDialog dialog(instance, dark, true, DM_VERSION_STRING);
	dialog.animation = 1.2f;
	dialog.set(s);
	SetWindowPos(dialog.hwnd, nullptr, -30000, -30000, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
	KillTimer(dialog.hwnd, ID_ANIMATE);
	UpdateWindow(dialog.hwnd); for (HWND c : {dialog.later, dialog.primary, dialog.notes}) UpdateWindow(c);
	savePng(dialog.hwnd, png);
}
}
