#pragma once
// Small drawing helpers shared by the update dialog and the installer so both look like the main window.
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objidl.h>
#include <gdiplus.h>
#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>

namespace dm::kit {
using namespace Gdiplus;
// Process-private fonts for Win32 controls and GDI+ painting. Resource bytes
// live for the lifetime of the executable. Destroy before GdiplusShutdown.
inline PrivateFontCollection* textFonts = nullptr;
struct SuiteFonts {
	PrivateFontCollection collection;
	HANDLE handles[2]{};
	explicit SuiteFonts(HINSTANCE instance) {
		for (int i = 0; i < 2; ++i) {
			auto resource = FindResourceW(instance, MAKEINTRESOURCEW(410 + i), RT_RCDATA);
			if (!resource) continue;
			auto bytes = LockResource(LoadResource(instance, resource));
			auto size = SizeofResource(instance, resource);
			if (!bytes || !size) continue;
			DWORD count = 0;
			handles[i] = AddFontMemResourceEx(bytes, size, nullptr, &count);
			collection.AddMemoryFont(bytes, static_cast<INT>(size));
		}
		if (collection.GetFamilyCount()) textFonts = &collection;
	}
	~SuiteFonts() {
		textFonts = nullptr;
		for (auto handle : handles) if (handle) RemoveFontMemResourceEx(handle);
	}
};
struct Palette { COLORREF bg, side, card, border, text, secondary, accent, selection, button, fill, warning; };
inline Palette palette(bool dark) {
	return dark ? Palette{RGB(29,29,31), RGB(35,35,37), RGB(40,40,43), RGB(61,61,65), RGB(239,239,242), RGB(164,164,174), RGB(103,207,230), RGB(43,70,80), RGB(56,56,60), RGB(33,133,161), RGB(255,174,143)}
	            : Palette{RGB(247,248,250), RGB(239,241,244), RGB(255,255,255), RGB(218,222,229), RGB(30,34,43), RGB(99,107,122), RGB(0,111,148), RGB(216,235,243), RGB(232,235,240), RGB(33,133,161), RGB(166,55,15)};
}
inline bool systemDark() {
	DWORD value = 1, size = sizeof(value);
	RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
	return value == 0;
}
inline Color color(COLORREF c, BYTE alpha = 255) { return Color(alpha, GetRValue(c), GetGValue(c), GetBValue(c)); }
inline void roundPath(GraphicsPath& path, RectF r, float radius) {
	float d = radius * 2;
	path.AddArc(r.X, r.Y, d, d, 180, 90); path.AddArc(r.GetRight() - d, r.Y, d, d, 270, 90);
	path.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0, 90); path.AddArc(r.X, r.GetBottom() - d, d, d, 90, 90); path.CloseFigure();
}
inline void rounded(Graphics& g, RectF rect, COLORREF fill, COLORREF edge, float radius = 12) {
	GraphicsPath p; roundPath(p, rect, radius); SolidBrush brush(color(fill)); Pen pen(color(edge)); g.FillPath(&brush, &p); g.DrawPath(&pen, &p);
}
inline void drawText(Graphics& g, const std::wstring& text, RectF rect, float size, COLORREF c, bool bold = false, bool center = false, bool wrap = false) {
	FontFamily family(L"Source Sans 3", dm::kit::textFonts); Font font(&family, size, bold ? FontStyleBold : FontStyleRegular, UnitPixel); SolidBrush brush(color(c));
	StringFormat f; f.SetTrimming(StringTrimmingEllipsisCharacter); if (!wrap) f.SetFormatFlags(StringFormatFlagsLineLimit);
	if (center) { f.SetAlignment(StringAlignmentCenter); f.SetLineAlignment(StringAlignmentCenter); }
	g.DrawString(text.c_str(), -1, &font, rect, &f, &brush);
}
// Height in layout units of `text` wrapped to `width`.
inline float measureText(Graphics& g, const std::wstring& text, float width, float size, bool bold = false) {
	FontFamily family(L"Source Sans 3", dm::kit::textFonts); Font font(&family, size, bold ? FontStyleBold : FontStyleRegular, UnitPixel);
	StringFormat f; RectF box; g.MeasureString(text.c_str(), -1, &font, RectF(0, 0, width, 10000), &f, &box);
	return box.Height;
}
// Reuse the executable's artwork in the app, updater and setup, including its transparent corners.
inline void drawLogo(Graphics& g, RectF r) {
	static auto icon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(101), IMAGE_ICON, 128, 128, LR_SHARED));
	Point bounds[] = {Point(int(r.X), int(r.Y)), Point(int(r.GetRight()), int(r.GetBottom()))};
	if (!icon || g.TransformPoints(CoordinateSpaceDevice, CoordinateSpaceWorld, bounds, 2) != Ok) return;
	if (HDC dc = g.GetHDC()) {
		DrawIconEx(dc, bounds[0].X, bounds[0].Y, icon, bounds[1].X - bounds[0].X, bounds[1].Y - bounds[0].Y, 0, nullptr, DI_NORMAL);
		g.ReleaseHDC(dc);
	}
}
inline void drawButton(const DRAWITEMSTRUCT* item, const Palette& c, bool primary, float dpi, const std::wstring& text) {
	Graphics g(item->hDC); g.SetSmoothingMode(SmoothingModeAntiAlias); g.SetTextRenderingHint(TextRenderingHintClearTypeGridFit);
	RectF r(float(item->rcItem.left), float(item->rcItem.top), float(item->rcItem.right - item->rcItem.left - 1), float(item->rcItem.bottom - item->rcItem.top - 1));
	{ SolidBrush back(color(c.bg)); g.FillRectangle(&back, RectF(r.X - 1, r.Y - 1, r.Width + 2, r.Height + 2)); }
	bool pressed = (item->itemState & ODS_SELECTED) != 0, disabled = (item->itemState & ODS_DISABLED) != 0;
	COLORREF fill = primary ? (pressed ? RGB(24,104,128) : c.fill) : (pressed ? c.selection : c.button);
	rounded(g, r, fill, primary ? fill : c.border, 7 * dpi);
	drawText(g, text, r, 14 * dpi, disabled ? c.secondary : primary ? RGB(255,255,255) : c.text, primary, true);
	if (item->itemState & ODS_FOCUS) { RECT f = item->rcItem; InflateRect(&f, -3, -3); DrawFocusRect(item->hDC, &f); }
}
inline void savePng(HWND window, const std::filesystem::path& file) {
	RECT r{}; GetClientRect(window, &r); HDC dc = GetDC(window), memory = CreateCompatibleDC(dc); HBITMAP bitmap = CreateCompatibleBitmap(dc, r.right, r.bottom); auto old = SelectObject(memory, bitmap);
	auto cleanup = [&] { SelectObject(memory, old); DeleteObject(bitmap); DeleteDC(memory); ReleaseDC(window, dc); };
	if (!PrintWindow(window, memory, PW_CLIENTONLY)) { cleanup(); throw std::runtime_error("Preview render failed"); }
	Bitmap image(bitmap, nullptr); CLSID encoder{}; UINT size = 0, count = 0; GetImageEncodersSize(&count, &size); std::vector<BYTE> data(size); auto codecs = reinterpret_cast<ImageCodecInfo*>(data.data()); GetImageEncoders(count, size, codecs);
	for (UINT i = 0; i < count; ++i) if (std::wstring(codecs[i].MimeType) == L"image/png") encoder = codecs[i].Clsid;
	std::filesystem::create_directories(file.parent_path()); auto result = image.Save(file.c_str(), &encoder, nullptr); cleanup();
	if (result != Ok) throw std::runtime_error("Cannot save preview PNG");
}
inline void saveBitmapPng(Bitmap& image, const std::filesystem::path& file) {
	CLSID encoder{}; UINT size = 0, count = 0; GetImageEncodersSize(&count, &size); std::vector<BYTE> data(size); auto codecs = reinterpret_cast<ImageCodecInfo*>(data.data()); GetImageEncoders(count, size, codecs);
	for (UINT i = 0; i < count; ++i) if (std::wstring(codecs[i].MimeType) == L"image/png") encoder = codecs[i].Clsid;
	std::filesystem::create_directories(file.parent_path());
	if (image.Save(file.c_str(), &encoder, nullptr) != Ok) throw std::runtime_error("Cannot save preview PNG");
}
}
