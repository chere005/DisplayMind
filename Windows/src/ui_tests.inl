// Runs only in --ui-self-test, with FixtureBackend, isolated data, and no tray,
// device watchers, login changes, wireless control or live display/audio writes.
static int uiSelfTest(Window& app,const fs::path& report) {
	Json::Array results; int failed=0;
	auto expect=[](bool condition,const std::string& why) { if (!condition) throw std::runtime_error(why); };
	auto test=[&](const std::string& name,const std::function<void()>& action) {
		try { action(); if (!app.error.empty()) throw std::runtime_error(app.error); results.push_back(Json::Object{{"name",name},{"passed",true}}); }
		catch (const std::exception& e) { ++failed; results.push_back(Json::Object{{"name",name},{"passed",false},{"error",e.what()}}); app.error.clear(); }
	};
	auto pump=[&](const std::function<bool()>& done,int ms=6000) {
		auto until=GetTickCount64()+ms;
		while (GetTickCount64()<until) {
			MSG message{}; while (PeekMessageW(&message,nullptr,0,0,PM_REMOVE)) { TranslateMessage(&message); DispatchMessageW(&message); }
			if (done()) return; std::this_thread::sleep_for(std::chrono::milliseconds(10));
		} throw std::runtime_error("Native UI did not finish before its deadline");
	};
	app.testMode=true;
	test("taskbar and tray use the native icons at each display scale",[&] {
		for (UINT dpi : {96u, 144u, 192u, GetDpiForWindow(app.hwnd)}) {
			app.setIcons(dpi);
			auto checkIcon = [&](WPARAM kind, int metric) {
				auto icon = reinterpret_cast<HICON>(SendMessageW(app.hwnd, WM_GETICON, kind, 0));
				ICONINFO info{};
				expect(icon && GetIconInfo(icon, &info), "Window icon missing");
				BITMAP bitmap{};
				GetObjectW(info.hbmColor, sizeof(bitmap), &bitmap);
				DeleteObject(info.hbmColor); DeleteObject(info.hbmMask);
				int size = GetSystemMetricsForDpi(metric, dpi);
				expect(bitmap.bmWidth == size && bitmap.bmHeight == size, "Incorrect icon size");
				if (kind == ICON_SMALL) expect(app.tray.hIcon == icon, "Tray has a different icon");
			};
			checkIcon(ICON_BIG, SM_CXICON);
			checkIcon(ICON_SMALL, SM_CXSMICON);
		}
	});
	test("closing hides to the tray after Windows announces the taskbar again",[&] {
		auto notify = app.notifyIcon; bool present = false, shell = true;
		app.notifyIcon = [&](DWORD message, NOTIFYICONDATAW*) -> BOOL {
			if (!shell) return FALSE;
			if (message == NIM_ADD) { if (present) return FALSE; present = true; return TRUE; }
			return present;
		};
		app.addTray(); bool first = app.trayReady;
		app.addTray(); bool again = app.trayReady; int close = app.closeCommand();
		shell = present = false; app.addTray(); int noTray = app.closeCommand();
		shell = true; int recovered = app.closeCommand();
		app.notifyIcon = notify; app.trayReady = false;
		expect(first && again && close == SW_HIDE, "An existing tray icon was treated as missing");
		expect(noTray == SW_MINIMIZE, "The window would be unreachable without a tray icon");
		expect(recovered == SW_HIDE, "Closing did not retry the tray icon");
	});
	test("native sidebar exposes all saved presets",[&] {
		expect(SendMessageW(app.ctl(C_PRESETS),LB_GETCOUNT,0,0)==3,"Missing sidebar presets");
	});
	test("native capture editor saves unchanged layout as confirmed",[&] {
		app.command(C_CAPTURE,0); expect(app.page==Page::editor,"Capture did not open editor"); SetWindowTextW(app.ctl(C_NAME),L"Captured fixture layout"); app.command(C_SAVE,0);
		expect(app.settings.presets.size()==4 && app.selectedPreset()->confirmed,"Capture did not preserve confirmation");
	});
	test("native rotation control invalidates automatic eligibility",[&] {
		app.command(C_EDIT,0); SendMessageW(app.ctl(C_DISPLAY),CB_SETCURSEL,1,0); app.command(C_DISPLAY,CBN_SELCHANGE); SendMessageW(app.ctl(C_ROTATION),CB_SETCURSEL,3,0); app.command(C_ROTATION,CBN_SELCHANGE); app.command(C_SAVE,0);
		expect(!app.selectedPreset()->confirmed && app.selectedPreset()->displays[1].rotation==270,"Changed layout was not saved correctly");
	});
	test("native Sound page retains selection through tabs",[&] {
		app.command(C_EDIT,0); app.command(C_TAB_SOUND,0); SendMessageW(app.ctl(C_AUDIO_OUT),CB_SETCURSEL,0,0); app.command(C_AUDIO_OUT,CBN_SELCHANGE); app.command(C_TAB_WIRELESS,0); app.command(C_TAB_SOUND,0);
		expect(app.selection(C_AUDIO_OUT)==0,"Sound selection was lost"); app.command(C_SAVE,0); expect(app.selectedPreset()->audio.output.empty(),"Do not change output was not saved");
	});
	test("native Make main translates every display",[&] {
		app.command(C_EDIT,0); SendMessageW(app.ctl(C_DISPLAY),CB_SETCURSEL,1,0); app.command(C_DISPLAY,CBN_SELCHANGE); app.command(C_MAIN,0); validate(app.draft.displays);
		expect(app.draft.displays[1].x==0 && app.draft.displays[0].x==-2560,"Primary translation failed"); app.command(C_CANCEL,0);
	});
	test("native preset duplicate keeps a distinct identity",[&] {
		auto before=app.selected; app.command(C_DUPLICATE,0); expect(app.settings.presets.size()==5 && app.selected!=before,"Duplicate reused original identity");
	});
	test("native rule editor saves explicit device condition",[&] {
		app.command(C_RULES,0); app.command(C_NEW_RULE,0); SetWindowTextW(app.ctl(C_NAME),L"Fixture dock rule"); auto i=std::find_if(app.ruleDevices.begin(),app.ruleDevices.end(),[](const auto& d) { return d.usb; });
		expect(i!=app.ruleDevices.end(),"No fixture USB device"); int row=int(i-app.ruleDevices.begin()); ListView_SetItemState(app.ctl(C_DEVICES),row,LVIS_SELECTED,LVIS_SELECTED); SendMessageW(app.ctl(C_CONDITION),CB_SETCURSEL,1,0); app.command(C_CONDITION,CBN_SELCHANGE); app.command(C_SAVE,0);
		expect(app.settings.rules.size()==2 && app.settings.rules.back().required.size()==1,"Rule condition was lost");
	});
	test("native rule priority reorder changes evaluation order",[&] {
		auto id=app.settings.rules[1].id; ListView_SetItemState(app.ctl(C_RULE_LIST),1,LVIS_SELECTED,LVIS_SELECTED); app.command(C_RULE_UP,0); expect(app.settings.rules[0].id==id,"Move up did not reorder rule");
	});
	test("native rule checkbox toggles enabled state",[&] {
		ListView_SetCheckState(app.ctl(C_RULE_LIST),0,FALSE); expect(!app.settings.rules[0].enabled,"Rule checkbox was not persisted");
	});
	test("native search keeps remembered offline conditions",[&] {
		auto offline=Device{"usb:fixture-offline","Offline fixture dock",true}; auto next=app.settings; next.known.push_back(offline); app.persist(next); app.startRule(&app.settings.rules[0]); SetWindowTextW(app.ctl(C_SEARCH),L"Offline fixture");
		expect(app.ruleDevices.size()==1 && app.ruleDevices[0].id==offline.id,"Offline devices are missing from the editor"); app.command(C_CANCEL,0);
	});
	test("native automatic toggle persists paused state",[&] {
		app.command(C_RULES,MenuCommand); auto old=app.settings.automatic; SendMessageW(app.ctl(C_AUTOMATIC),BM_CLICK,0,0); expect(app.settings.automatic!=old,"Automatic switching toggle did not persist");
	});
	test("native tray automation toggles even while the rules page is open", [&] {
		auto old = app.settings.automatic;
		app.command(C_AUTOMATIC, MenuCommand);
		expect(app.settings.automatic != old && app.checked(C_AUTOMATIC) == app.settings.automatic, "Tray and rules page did not stay in sync");
	});
	test("connection rules and automatic switching sit behind the ••• menu",[&] {
		auto kept=app.settings; auto state=[&](int id) { auto menu=app.presetMenu(); auto flags=GetMenuState(menu,id,MF_BYCOMMAND); DestroyMenu(menu); return flags; };
		auto inTray=[&] { auto rows=app.trayEntries(); return std::any_of(rows.begin(),rows.end(),[](const auto& e) { return e.id==C_AUTOMATIC; }); };
		app.command(C_RULES,MenuCommand); expect(app.page==Page::rules && app.ctl(C_AUTOMATIC),"The menu did not open the rules with their switch");
		expect(GetFocus()==app.ctl(C_RULE_LIST),"The rules page opened without the keyboard");
		RECT done{}; GetWindowRect(app.ctl(C_RULES_DONE),&done); MapWindowPoints(nullptr,app.hwnd,reinterpret_cast<POINT*>(&done),2); expect(done.bottom<=app.px(84),"Done is not in the header, so a short window hides it");
		app.command(C_RULES_DONE,0); expect(app.page==Page::presets && !app.ctl(C_RULES) && !app.ctl(C_AUTOMATIC),"The sidebar still shows the rule controls");
		expect(GetFocus()==app.ctl(C_MORE),"Done lost the keyboard");
		if (!app.settings.automatic) app.command(C_AUTOMATIC,MenuCommand);
		app.busy=true; bool grey=(state(C_RULES)&MF_GRAYED) && (state(C_AUTOMATIC)&MF_GRAYED); app.busy=false; expect(grey,"The menu offers the rules while a layout is being applied");
		expect(state(C_RULES)!=UINT(-1) && (state(C_AUTOMATIC)&MF_CHECKED) && inTray(),"The menu does not show automatic switching as on");
		auto none=app.settings; none.rules.clear(); app.persist(none); app.build();
		expect(!app.settings.automatic && (state(C_AUTOMATIC)&MF_GRAYED) && !(state(C_AUTOMATIC)&MF_CHECKED) && !inTray(),"Without a rule automatic switching is still offered");
		app.command(C_AUTOMATIC,MenuCommand); expect(!app.settings.automatic,"Automatic switching went on without a rule");
		app.command(C_RULES,MenuCommand); expect(!app.ctl(C_AUTOMATIC),"The empty rules page shows a switch that does nothing"); app.command(C_RULES_DONE,0);
		app.persist(kept); app.build();
	});
	test("open at login and the data folder sit in the ••• menu",[&] {
		expect(!app.ctl(C_LOGIN) && !app.ctl(C_FOLDER),"The sidebar still shows them");
		app.busy=true; auto menu=app.presetMenu(); auto login=GetMenuState(menu,C_LOGIN,MF_BYCOMMAND), folder=GetMenuState(menu,C_FOLDER,MF_BYCOMMAND); DestroyMenu(menu); app.busy=false;
		expect(login!=UINT(-1) && folder!=UINT(-1) && !(login&MF_GRAYED) && !(folder&MF_GRAYED),"The menu does not always offer them");
	});
	test("native Apply verifies before offering Revert",[&] {
		app.page=Page::presets; app.selected=app.settings.presets[3].id; app.build(); app.command(C_APPLY,0); pump([&]{return !app.busy;});
		expect(!app.pending.empty() && app.recovery.pending()->state=="verified" && IsWindow(app.ctl(C_REVERT)),"Revert was not offered after verification");
	});
	test("native Revert restores fixture layout through watchdog",[&] {
		app.command(C_REVERT,0); pump([&]{return app.pending.empty() && !app.busy;}); expect(matches(demoHardware().displays,app.hardware.displays),"Independent rollback did not restore fixture state");
	});
	test("native Keep confirms edited preset for rules",[&] {
		app.command(C_APPLY,0); pump([&]{return !app.busy;}); app.command(C_KEEP,0); expect(app.pending.empty() && app.selectedPreset()->confirmed,"Keep did not confirm preset");
	});
	test("native no-op Apply leaves no recovery journal",[&] {
		app.command(C_APPLY,0); pump([&]{return !app.busy;}); expect(app.pending.empty() && !app.recovery.pending(),"Unchanged layout opened a recovery journal");
	});
	test("native settle timer runs an eligible rule after 3 seconds",[&] {
		app.settings=demoSettings(); app.settings.presets[0].displays[1].rotation=90; app.settings.automatic=true; app.fixtureAutomation=true; app.gate.reset(); app.page=Page::presets; app.build(); app.settle();
		pump([&]{return !app.busy && app.active==app.settings.presets[0].id;},7000);
		expect(app.pending.empty() && !app.recovery.pending(), "Automatic rule opened a manual revert window");
		app.fixtureAutomation=false;
	});
	test("native editor keeps name and position through rebuilding",[&] {
		app.selected=app.settings.presets[0].id; app.startEditor(app.settings.presets[0]); SetWindowTextW(app.ctl(C_NAME),L"Name survives rebuilding"); SendMessageW(app.ctl(C_DISPLAY),CB_SETCURSEL,1,0); app.command(C_DISPLAY,CBN_SELCHANGE); SetWindowTextW(app.ctl(C_X),L"2800"); app.build();
		expect(textOf(app.ctl(C_NAME))==L"Name survives rebuilding" && textOf(app.ctl(C_X))==L"2800","Draft values were lost when controls rebuilt"); app.command(C_CANCEL,0);
	});
	test("native folders retain the selected preset and its rules after inline rename", [&] {
		app.command(C_ADD_FOLDER, 0);
		SetWindowTextW(app.ctl(C_INLINE_NAME), L"Workspaces");
		app.command(C_INLINE_SAVE, 0);
		auto preset = app.selected;
		auto rules = app.settings.rules;
		app.command(C_MOVE_PRESET + 1, MenuCommand);
		expect(app.selectedPreset()->folder == app.settings.folders.front().id, "Folder move lost the preset");
		SendMessageW(app.ctl(C_PRESETS), LB_SETCURSEL, 0, 0);
		app.command(C_PRESETS, LBN_SELCHANGE);
		expect(app.settings.folders.front().collapsed && app.selected == preset, "Collapsing the folder changed the active selection");
		app.command(C_RENAME, MenuCommand);
		SetWindowTextW(app.ctl(C_INLINE_NAME), L"Desk setup");
		app.command(C_INLINE_SAVE, 0);
		expect(!app.settings.folders.front().collapsed && app.selectedPreset()->name == "Desk setup" && app.settings.rules == rules, "Rename did not reveal the unchanged preset identity");
	});
	test("native display filter supports all and any without rebuilding its controls", [&] {
		app.command(C_FILTER, 0);
		auto filters = app.ctl(C_FILTER_DISPLAYS);
		for (size_t i = 0; i < app.filterDevices.size(); ++i) if (app.filterDevices[i].id != "fixture:portrait") ListView_SetCheckState(filters, int(i), TRUE);
		auto visible = [&] { return std::count_if(app.sidebarRows.begin(), app.sidebarRows.end(), [](const SidebarRow& row) { return !row.heading; }); };
		expect(app.displayFilter.size() == 2 && visible() == 2, "All selected displayed the wrong presets");
		SendMessageW(app.ctl(C_FILTER_MODE), CB_SETCURSEL, 1, 0);
		app.command(C_FILTER_MODE, CBN_SELCHANGE);
		expect(app.ctl(C_FILTER_DISPLAYS) == filters && visible() == 3, "Any selected lost the controls or displayed the wrong presets");
	});
	test("native editor refuses overlap without losing the draft or saved preset", [&] {
		app.settings = demoSettings(); app.selected = app.settings.presets[0].id; app.startEditor(app.settings.presets[0]);
		auto original = app.settings.presets[0];
		SendMessageW(app.ctl(C_DISPLAY), CB_SETCURSEL, 1, 0); app.command(C_DISPLAY, CBN_SELCHANGE);
		SetWindowTextW(app.ctl(C_X), L"2200"); app.command(C_SAVE, 0);
		expect(app.page == Page::editor && app.settings.presets[0] == original && app.error.find("overlap") != std::string::npos, "Invalid arrangement replaced the saved preset");
		app.error.clear(); app.command(C_CANCEL, 0);
	});
	test("native editor refuses separated displays and retains exact coordinates", [&] {
		app.startEditor(app.settings.presets[0]); SendMessageW(app.ctl(C_DISPLAY), CB_SETCURSEL, 1, 0); app.command(C_DISPLAY, CBN_SELCHANGE);
		SetWindowTextW(app.ctl(C_X), L"9000"); app.command(C_SAVE, 0);
		expect(app.page == Page::editor && app.draft.displays[1].x == 9000 && app.error.find("separated") != std::string::npos, "Separated arrangement was saved");
		app.error.clear(); app.command(C_CANCEL, 0);
	});
	test("native drag release snaps to a valid adjacent position", [&] {
		app.startEditor(app.settings.presets[0]); app.displayIndex = 1; app.build();
		app.dragIndex = 1; app.dragX = 2560; app.dragY = 0; app.draft.displays[1].x = 2200;
		SendMessageW(app.canvas, WM_LBUTTONUP, 0, 0);
		expect(app.draft.displays[1].x == 2560 && arrangementIssue(app.draft.displays).empty(), "Drag release left an overlap");
		app.command(C_CANCEL, 0);
	});
	test("native unsaved preset follows repeated dock changes while preserving edits", [&] {
		app.settings = demoSettings(); app.hardware = demoHardware();
		app.hardware.displays[0].monitor = {123, 456, "", "Studio Display"}; app.rememberHardware(true);
		app.startEditor(app.settings.presets[0]); SetWindowTextW(app.ctl(C_NAME), L"Unsaved desk name");
		app.draft.audio.output.clear(); app.draft.displays[0].mode.numerator = 75;
		for (const auto& id : {"fixture:dock-two", "fixture:dock-three"}) {
			auto next = app.hardware; auto old = next.displays[0].id;
			next.displays[0].id = id; next.devices[0].id = std::string("display:") + id;
			next.modes[id] = next.modes[old]; next.modes.erase(old);
			dynamic_cast<FixtureBackend&>(*app.backend).hardware = next;
			app.refresh(); pump([&] { return !app.busy; });
			expect(app.draft.displays[0].id == id && app.settings.presets[1].displays[1].mirror == id, "Draft or mirror retained the previous dock path");
		}
		expect(app.draft.name == "Unsaved desk name" && app.draft.audio.output.empty() && app.draft.displays[0].mode.numerator == 75, "Reconnection overwrote unsaved changes");
		app.command(C_CANCEL, 0);
	});
	test("native rule draft and selected condition follow a dock change", [&] {
		app.settings = demoSettings(); app.hardware = demoHardware();
		app.hardware.displays[0].monitor = {123, 456, "text:A", "Studio Display"}; app.rememberHardware(true);
		app.startRule(&app.settings.rules[0]);
		app.draftRule.absent.push_back({"display:fixture:studio", "Studio Display"});
		app.selectedCondition = "display:fixture:studio";
		app.hardware.displays[0].id = "fixture:dock-next"; app.hardware.devices[0].id = "display:fixture:dock-next";
		app.rememberHardware(true); app.updateRuleDevices();
		expect(app.draftRule.absent.back().id == "display:fixture:dock-next" && app.selectedCondition == "display:fixture:dock-next", "Unsaved rule retained its disconnected identity");
		app.command(C_CANCEL, 0);
	});
	test("native preset reorder keeps the selection and drives the tray order", [&] {
		app.settings = demoSettings(); app.displayFilter.clear(); app.page = Page::presets;
		app.selected = app.settings.presets[0].id; app.build();
		auto rowOf = [&](const std::string& id) { for (size_t i = 0; i < app.sidebarRows.size(); ++i) if (!app.sidebarRows[i].heading && app.sidebarRows[i].id == id) return int(i); return -1; };
		auto trayNames = [&] { std::vector<std::wstring> names; for (const auto& e : app.trayEntries()) if (e.kind == MenuEntry::Kind::item && e.id >= 1000 && e.id < 2000) names.push_back(e.text); return names; };
		auto moved = app.selected;
		expect(!app.moveSelected(-1, true) && app.moveSelected(1, true), "Move up/down availability is wrong at the top");
		app.command(C_PRESET_DOWN, MenuCommand);
		expect(app.settings.presets[1].id == moved && app.selected == moved, "Move down did not reorder or lost the selection");
		expect(int(SendMessageW(app.ctl(C_PRESETS), LB_GETCURSEL, 0, 0)) == rowOf(moved) && rowOf(moved) == 1, "The list did not keep the moved preset selected");
		expect(trayNames() == std::vector<std::wstring>{wide(app.settings.presets[0].name), wide(app.settings.presets[1].name), wide(app.settings.presets[2].name)}, "Tray menu did not follow the new order");
		SetFocus(app.ctl(C_PRESETS));
		expect(app.sidebarKey(app.ctl(C_PRESETS), WM_SYSKEYDOWN, VK_UP) && app.settings.presets[0].id == moved && app.selected == moved, "Alt+Up did not move the preset back");
		expect(!app.sidebarKey(app.ctl(C_PRESETS), WM_KEYDOWN, VK_UP) && !app.sidebarKey(app.ctl(C_CAPTURE), WM_SYSKEYDOWN, VK_UP), "Plain arrows or other controls reordered presets");
		app.settings.folders = {{"fixture:work", "Work"}}; app.settings.presets[1].folder = "fixture:work"; app.build();
		expect(app.moveSelected(1, true) && app.settings.presets[1].folder == "fixture:work", "Setup");
		app.command(C_PRESET_DOWN, MenuCommand);
		expect(app.settings.presets[2].id == moved && app.settings.presets[1].folder == "fixture:work" && !app.moveSelected(1, true), "Move down crossed a folder boundary");
	});
	test("every menu row is drawn in Source Sans 3 and keeps its spoken text", [&] {
		for (bool bold : {false, true}) {
			HDC dc = GetDC(nullptr); auto font = menuFont(96, bold); auto old = SelectObject(dc, font); wchar_t face[LF_FACESIZE]{}; GetTextFaceW(dc, LF_FACESIZE, face);
			SelectObject(dc, old); DeleteObject(font); ReleaseDC(nullptr, dc);
			expect(std::wstring(face) == L"Source Sans 3", "The menu font is not loaded");
		}
		app.settings = demoSettings(); app.page = Page::presets; app.selected = app.settings.presets[0].id;
		app.settings.folders = {{"fixture:work", "Work & home"}}; app.settings.presets[1].folder = "fixture:work"; app.build();
		int rows = 0, submenus = 0;
		std::function<void(HMENU)> check = [&](HMENU menu) {
			expect(GetMenuItemCount(menu) > 0, "Empty menu");
			for (int i = 0; i < GetMenuItemCount(menu); ++i) {
				MENUITEMINFOW info{sizeof(info)}; info.fMask = MIIM_FTYPE | MIIM_DATA | MIIM_SUBMENU;
				expect(GetMenuItemInfoW(menu, UINT(i), TRUE, &info) && (info.fType & MFT_OWNERDRAW) && info.dwItemData, "Windows draws a menu row in its own font");
				const auto& spoken = *reinterpret_cast<const MSAAMENUINFO*>(info.dwItemData); const auto& row = *reinterpret_cast<const MenuRow*>(info.dwItemData);
				bool separator = (info.fType & MFT_SEPARATOR) != 0;
				expect(spoken.dwMSAASignature == DWORD(MSAA_MENU_SIG) && std::wstring(spoken.pszWText, spoken.cchWText) == row.label && row.label.empty() == separator, "Screen readers cannot read a menu row");
				MEASUREITEMSTRUCT size{}; size.CtlType = ODT_MENU; size.itemData = info.dwItemData; SendMessageW(app.hwnd, WM_MEASUREITEM, 0, reinterpret_cast<LPARAM>(&size));
				expect(size.itemHeight > 0 && (separator || size.itemWidth > 0), "A menu row has no size");
				++rows; if (info.hSubMenu) { ++submenus; expect(row.submenu, "A submenu has no arrow"); check(info.hSubMenu); }
			}
		};
		app.startEditor(app.settings.presets[0]); app.displayIndex = 1; std::vector<std::pair<int,int>> positions;
		auto place = app.placeMenu(positions); check(place); expect(size_t(GetMenuItemCount(place)) == positions.size(), "Place beside lost a position"); DestroyMenu(place);
		app.command(C_CANCEL, 0);
		for (auto build : {&Window::trayMenu, &Window::presetMenu}) { auto menu = (app.*build)(); check(menu); DestroyMenu(menu); }
		auto folder = app.folderMenu("fixture:work"); check(folder); DestroyMenu(folder);
		expect(rows > 20 && submenus == 1, "A menu was not checked");
	});
	test("a typed letter finds its menu row", [&] {
		MenuRows rows; HMENU menu = CreatePopupMenu();
		addMenuRow(rows, menu, MF_DISABLED, 0, L"Desk", MenuEntry::Kind::heading); addMenuRow(rows, menu, 0, 1, L"Desk one"); addMenuRow(rows, menu, MF_GRAYED, 2, L"Desk off"); addMenuRow(rows, menu, 0, 3, L"desk two"); addMenuSeparator(rows, menu); addMenuRow(rows, menu, 0, 4, L"Quit");
		auto typed = [&](wchar_t key) { return SendMessageW(app.hwnd, WM_MENUCHAR, MAKEWPARAM(key, MF_POPUP), reinterpret_cast<LPARAM>(menu)); };
		bool first = typed(L'd') == MAKELRESULT(1, MNC_SELECT), only = typed(L'Q') == MAKELRESULT(5, MNC_EXECUTE), none = HIWORD(typed(L'z')) == MNC_IGNORE;
		MENUITEMINFOW lit{sizeof(lit)}; lit.fMask = MIIM_STATE; lit.fState = MFS_HILITE; SetMenuItemInfoW(menu, 1, TRUE, &lit); bool second = typed(L'D') == MAKELRESULT(3, MNC_SELECT);
		DestroyMenu(menu);
		expect(first && only && none && second, "Typing a letter chose the wrong menu row");
	});
	test("the window scroll bar shows only when the page does not fit", [&] {
		RECT kept{}; GetWindowRect(app.hwnd, &kept);
		auto resize = [&](int height) { SetWindowPos(app.hwnd, nullptr, 0, 0, app.px(1180), app.px(height), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE); };
		auto bar = [&] { return (GetWindowLongPtrW(app.hwnd, GWL_STYLE) & WS_VSCROLL) != 0; };
		app.settings = demoSettings(); app.selected = app.settings.presets[0].id; resize(850);
		auto& preset = app.settings.presets[0];
		while (preset.displays.size() < 3) preset.displays.push_back(preset.displays.back());
		preset.displays.resize(3); preset.audio.output = "fixture:out"; preset.audio.input = "fixture:in"; preset.receiver.clear();
		std::string shown;
		for (auto [page, name] : {std::pair{Page::presets, "presets"}, {Page::rules, "rules"}, {Page::editor, "editor"}, {Page::ruleEditor, "rule editor"}}) {
			app.page = page; app.draft = demoSettings().presets[0]; app.draftRule = app.settings.rules.empty() ? Rule{} : app.settings.rules[0]; app.scroll = 0; app.build();
			if (bar()) shown += std::string(shown.empty() ? "" : ", ") + name + " " + std::to_string(app.totalHeight) + "/" + std::to_string(app.height);
		}
		app.page = Page::presets; app.scroll = 0; app.build();
		resize(660); bool shortBar = bar();
		app.page = Page::rules; app.build(); bool shortRules = bar(); app.page = Page::presets; app.build();
		SendMessageW(app.hwnd, WM_VSCROLL, SB_PAGEDOWN, 0); int down = app.scroll, furthest = app.totalHeight - app.height;
		resize(850); bool grown = bar(); int left = app.scroll;
		SetWindowPos(app.hwnd, nullptr, 0, 0, kept.right-kept.left, kept.bottom-kept.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
		app.settings = demoSettings(); app.page = Page::presets; app.selected = app.settings.presets[0].id; app.build();
		expect(shown.empty(), "Scroll bar on a page that fits: " + shown);
		expect(shortBar && furthest > 0 && down == furthest, "A short window cannot scroll to the end");
		expect(!shortRules, "The rules list did not shrink to a short window");
		expect(!grown && left == 0, "A taller window stayed scrolled");
	});
	test("the update window scrolls only release notes that do not fit", [&] {
		std::string line = "A change that fits on one line", five = line, thirty = line;
		for (int i = 1; i < 30; ++i) { if (i < 5) five += "\n" + line; thirty += "\n" + line; }
		std::string wrapped; for (int i = 0; i < 120; ++i) wrapped += "one long paragraph ";
		expect(updateNotesScroll(app.instance, {line, five, thirty, wrapped, five}) == std::vector<bool>{false, false, true, true, false}, "The notes show the wrong scroll bar");
	});
	atomicWrite(report,Json(Json::Object{{"passed",int(results.size())-failed},{"failed",failed},{"results",results},{"fixtureBackendsOnly",true},{"liveDisplayWrites",0}}).dump()+"\n"); return failed ? 1 : 0;
}
