// Fixture-only: no network, no real install, no live settings.
static std::string releaseJson(const std::string& tag,const std::string& version,bool draft=false,bool prerelease=false,const std::string& body="Notes",bool assets=true,const std::string& base="https://github.com/chere005/DisplayMind/releases/download") {
	auto setup="DisplayMind-Setup-"+version+"-x64.exe";
	auto asset=[&](const std::string& name,const std::string& state){ return "{\"name\":\""+name+"\",\"state\":\""+state+"\",\"size\":1234,\"browser_download_url\":\""+base+"/"+tag+"/"+name+"\",\"uploader\":{\"login\":\"x\",\"site_admin\":false}}"; };
	return "{\"url\":\"https://api.github.com/x\",\"tag_name\":\""+tag+"\",\"draft\":"+(draft?"true":"false")+",\"prerelease\":"+(prerelease?"true":"false")+",\"body\":"+(body.empty()?"null":"\""+body+"\"")+",\"assets\":["+(assets?asset(setup,"uploaded")+","+asset(setup+".sha256","uploaded"):"")+"],\"author\":{\"login\":\"y\",\"gravatar_id\":\"\"},\"reactions\":{\"total_count\":0}}";
}
static std::string releaseList(const std::vector<std::string>& releases) { std::string out="["; for (size_t i=0;i<releases.size();++i) out+=(i?",":"")+releases[i]; return out+"]"; }
static void write(const fs::path& path,const std::string& text) { atomicWrite(path,text); }
static void updateTests(Tests& t) {
	auto github=UpdateFeed::github();
	t.test("tray and dialog previews offer the next Windows minor",[]{
		auto offer = ReleaseUpdate::preview();
		expect(isNewerVersion(offer.version, DM_VERSION_STRING));
		expect(versionComponents(offer.version) == std::vector<int>{DM_MAJOR, DM_MINOR + 1, 0});
		expect(offer.tag == "windows-v" + offer.version);
	});
	t.test("update versions need three exact numbers",[]{ expect(versionComponents("1.9.0")&&!versionComponents("1.9")&&!versionComponents("1.09.0")&&!versionComponents("1.9.0.1")&&!versionComponents("v1.9.0")&&!versionComponents("1.a.0")&&!versionComponents("")); expect(isNewerVersion("1.10.0","1.9.0")&&!isNewerVersion("1.9.0","1.9.0")&&!isNewerVersion("1.8.9","1.9.0")&&isNewerVersion("2.0.0","1.99.99")); });
	t.test("update offers the newest windows release only",[=]{
		auto list=releaseList({releaseJson("v9.0.0","9.0.0"),releaseJson("windows-v1.10.0","1.10.0"),releaseJson("windows-v1.9.0","1.9.0"),releaseJson("windows-v1.11.0","1.11.0",true),releaseJson("windows-v1.12.0","1.12.0",false,true)});
		auto scan=scanReleases(list,"1.9.0",github); expect(scan.update && scan.update->version=="1.10.0" && scan.update->tag=="windows-v1.10.0" && scan.sawWindowsRelease && scan.releases==5);
		expect(scan.update->setupName()=="DisplayMind-Setup-1.10.0-x64.exe" && scan.update->downloadUrl==L"https://github.com/chere005/DisplayMind/releases/download/windows-v1.10.0/DisplayMind-Setup-1.10.0-x64.exe" && scan.update->checksumUrl==scan.update->downloadUrl+L".sha256" && scan.update->notes=="Notes");
		expect(!scanReleases(list,"1.10.0",github).update && !scanReleases(list,"2.0.0",github).update);
	});
	t.test("update never offers a macOS tag",[=]{ auto scan=scanReleases(releaseList({releaseJson("v9.0.0","9.0.0")}),"1.9.0",github); expect(!scan.update && !scan.sawWindowsRelease); });
	t.test("update needs uploaded assets at the feed's own addresses",[=]{
		expect(!scanReleases(releaseList({releaseJson("windows-v1.10.0","1.10.0",false,false,"n",false)}),"1.9.0",github).update);
		expect(!scanReleases(releaseList({releaseJson("windows-v1.10.0","1.10.0",false,false,"n",true,"https://example.com/elsewhere")}),"1.9.0",github).update);
		auto pending=releaseJson("windows-v1.10.0","1.10.0"); auto at=pending.find("\"uploaded\""); pending.replace(at,10,"\"starter\""); expect(!scanReleases("["+pending+"]","1.9.0",github).update);
	});
	t.test("update accepts one release object and null notes",[=]{ auto scan=scanReleases(releaseJson("windows-v1.10.0","1.10.0",false,false,""),"1.9.0",github); expect(scan.update && scan.update->notes.empty()); });
	t.test("update rejects malformed feed data",[=]{ rejects([&]{ scanReleases("{not json","1.9.0",github); }); rejects([&]{ scanReleases("[{\"tag_name\":\"windows-v1.10.0\",\"tag_name\":1}]","1.9.0",github); }); });
	t.test("update skips a damaged release and keeps the rest",[=]{ auto scan=scanReleases("[{\"tag_name\":7},"+releaseJson("windows-v1.10.0","1.10.0")+"]","1.9.0",github); expect(scan.update && scan.update->version=="1.10.0"); });
	t.test("update feed override accepts loopback only",[]{
		auto local=UpdateFeed::fromEnvironment(L"http://127.0.0.1:18101/"); expect(local.releasesUrl==L"http://127.0.0.1:18101/releases" && local.asset("t","n")==L"http://127.0.0.1:18101/download/t/n" && !local.paged);
		for (auto bad:{L"http://example.com",L"https://evil.test/feed",L"ftp://127.0.0.1",L"not a url",L""}) expect(UpdateFeed::fromEnvironment(bad).releasesUrl==UpdateFeed::github().releasesUrl);
		expect(UpdateFeed::fromEnvironment(L"http://localhost:18102").releasesUrl==L"http://localhost:18102/releases");
	});
	t.test("update back-off follows GitHub's headers",[]{
		int64_t now=1000000000000;
		expect(!retryAfter(200,{},now) && !retryAfter(404,{},now) && !retryAfter(403,{},now) && !retryAfter(403,{{"x-ratelimit-remaining","12"}},now));
		expect(retryAfter(429,{},now)==now+3600000 && retryAfter(403,{{"x-ratelimit-remaining","0"}},now)==now+3600000);
		expect(retryAfter(429,{{"retry-after","120"}},now)==now+120000 && retryAfter(403,{{"retry-after","5"}},now)==now+60000);
		expect(retryAfter(403,{{"x-ratelimit-remaining","0"},{"x-ratelimit-reset",std::to_string(now/1000+600)}},now)==now+630000);
		expect(retryAfter(429,{{"retry-after","999999999"}},now)==now+86400000 && retryAfter(429,{{"x-ratelimit-reset","1"}},now)==now+60000);
	});
	t.test("update sha256 known answers",[]{ expect(sha256Text("abc")=="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && sha256Text("")=="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"); });
	t.test("update checksum must match the published file",[]{
		auto dir=temp(); auto file=dir/L"DisplayMind-Setup-1.10.0-x64.exe"; write(file,"payload"); auto hash=sha256File(file); auto name=narrow(file.filename().wstring());
		checkChecksum(file,hash+"  "+name+"\n",name); checkChecksum(file,hash+" *"+name,name);
		std::string upper=hash; for (auto& c:upper) c=char(std::toupper(static_cast<unsigned char>(c))); checkChecksum(file,upper+"  "+name,name);
		rejects([&]{ checkChecksum(file,std::string(64,'0')+"  "+name,name); });
		rejects([&]{ checkChecksum(file,hash+"  other.exe",name); });
		rejects([&]{ checkChecksum(file,hash,name); });
		rejects([&]{ checkChecksum(file,hash.substr(1)+"  "+name,name); });
		rejects([&]{ checkChecksum(file,"",name); });
	});
	t.test("update reads a file's product version",[]{ auto v=fileProductVersion(L"C:\\Windows\\System32\\notepad.exe"); expect(versionComponents(v).has_value(),"notepad version "+v); expect(fileProductVersion(L"C:\\no\\such\\file.exe").empty()); auto dir=temp(); write(dir/L"plain.exe","MZ not a pe"); expect(fileProductVersion(dir/L"plain.exe").empty()); });
	t.test("update notes become plain text and stay short",[]{ expect(plainNotes("## Title\r\n- **one**\n* `two`\nplain")=="Title\n\xE2\x80\xA2 one\n\xE2\x80\xA2 two\nplain"); auto cut=plainNotes(std::string(5000,'x')+"\xC3\xA9",100); expect(cut.size()<=104 && cut.ends_with("\xE2\x80\xA6")); auto u=plainNotes(std::string(99,'a')+"\xE2\x82\xAC\xE2\x82\xAC",100); expect(u.ends_with("\xE2\x80\xA6") && u.find("\xE2\x82")==std::string::npos); });
	t.test("update guard blocks while a change or restore is in flight",[]{
		auto dir=temp(); expect(recoveryBlock(dir).empty() && recoveryBlock(dir/L"missing").empty());
		write(dir/L"settings.json","{}"); expect(recoveryBlock(dir).empty());
		write(dir/L"pending-change.json","{}"); expect(recoveryBlock(dir).find("waiting")!=std::string::npos); fs::remove(dir/L"pending-change.json");
		write(dir/L"restoring-a.json","{}"); expect(recoveryBlock(dir).find("restoring")!=std::string::npos);
		expect(recoveryBlock(dir,fs::file_time_type::clock::now()+std::chrono::minutes(10)).empty());
	});
	t.test("update settings migrate from schema 1 without loss",[]{
		auto dir=temp(); auto s=demoSettings(); s.folders={{"fixture:work","Work",true,true}}; s.presets[0].folder="fixture:work"; s.automatic=false;
		auto text=encode(s).dump();
		auto j=Json::parse(text); auto& o=std::get<Json::Object>(j.value); o["schemaVersion"]=1; o.erase("checkForUpdates");
		auto& folders=std::get<Json::Array>(o["folders"].value); for (auto& f:folders) std::get<Json::Object>(f.value).erase("showInMenu");
		auto v1=j.dump(); write(dir/L"settings.json",v1);
		auto loaded=loadSettings(dir); expect(loaded.schema==2 && loaded.checkUpdates && loaded.folders[0].showInMenu && loaded.folders[0].collapsed && !loaded.automatic);
		auto expected=s; expected.checkUpdates=true; expect(loaded==expected,"v1 content differs after migration");
		expect(readText(dir/L"settings.json")==v1,"loading must not rewrite the file");
		loaded.folders[0].showInMenu=false; loaded.checkUpdates=false; saveSettings(dir,loaded);
		expect(readText(dir/L"settings.schema1.json")==v1,"schema 1 copy kept"); expect(Json::parse(readText(dir/L"settings.json")).at("schemaVersion").number()==2);
		auto again=loadSettings(dir); expect(again==loaded && !again.folders[0].showInMenu && !again.checkUpdates);
		saveSettings(dir,again); expect(readText(dir/L"settings.schema1.json")==v1,"schema 1 copy is never overwritten");
	});
	t.test("update checker: manual says current, quiet stays silent",[]{
		auto dir=temp(); UpdateConfig c; c.installedVersion="1.9.0"; c.dataFolder=dir; c.fetch=[](const UpdateFeed&,int){ return releaseList({releaseJson("windows-v1.9.0","1.9.0")}); };
		UpdateChecker quiet(c); quiet.check(false); expect(quiet.state().phase==UpdatePhase::idle);
		UpdateChecker manual(c); manual.check(true); expect(manual.state().phase==UpdatePhase::current);
		manual.dismiss(); expect(manual.state().phase==UpdatePhase::idle);
	});
	t.test("update checker announces a version once and keeps the offer",[]{
		auto dir=temp(); UpdateConfig c; c.installedVersion="1.9.0"; c.dataFolder=dir; int announced=0; c.announce=[&](const ReleaseUpdate& u){ ++announced; expect(u.version=="1.10.0"); };
		c.fetch=[](const UpdateFeed&,int){ return releaseList({releaseJson("v9.0.0","9.0.0"),releaseJson("windows-v1.10.0","1.10.0")}); };
		{ UpdateChecker a(c); a.check(false); expect(a.state().phase==UpdatePhase::available && a.state().available && announced==1); a.dismiss(); expect(a.state().phase==UpdatePhase::available); }
		{ UpdateChecker b(c); b.check(false); expect(announced==1,"announced again after restart"); }
		{ UpdateChecker d(c); d.setPresenting(true); d.check(false); expect(d.state().phase==UpdatePhase::idle,"a quiet check is skipped while the window shows a result"); d.check(true); expect(d.state().phase==UpdatePhase::available && announced==1); }
	});
	t.test("update checker pages through releases until it sees a windows tag",[]{
		UpdateConfig c; c.installedVersion="1.9.0"; int pages=0; c.feed.paged=true;
		c.fetch=[&](const UpdateFeed&,int page){ pages=page; std::vector<std::string> list; for (int i=0;i<100;++i) list.push_back(releaseJson("v1."+std::to_string(i)+".0","1."+std::to_string(i)+".0")); if (page==3) list={releaseJson("windows-v1.10.0","1.10.0")}; return releaseList(list); };
		UpdateChecker a(c); a.check(true); expect(pages==3 && a.state().phase==UpdatePhase::available);
		int onePage=0; c.feed.paged=false; c.fetch=[&](const UpdateFeed&,int){ ++onePage; return releaseList({releaseJson("v1.0.0","1.0.0")}); }; UpdateChecker b(c); b.check(true); expect(onePage==1 && b.state().phase==UpdatePhase::current);
	});
	t.test("update checker backs off until GitHub's reset and persists it",[]{
		auto dir=temp(); UpdateConfig c; c.installedVersion="1.9.0"; c.dataFolder=dir; int64_t clock=1000000; int calls=0; c.now=[&]{ return clock; };
		c.fetch=[&](const UpdateFeed&,int)->std::string{ ++calls; throw RateLimited(clock+3600000); };
		{ UpdateChecker a(c); a.check(true); expect(calls==1 && a.state().phase==UpdatePhase::limited && a.state().until==clock+3600000); }
		{ UpdateChecker b(c); b.check(false); expect(calls==1 && b.state().phase==UpdatePhase::idle,"quiet check must wait"); b.check(true); expect(calls==1 && b.state().phase==UpdatePhase::limited,"manual check reports the wait without asking"); }
		clock+=3600001; c.fetch=[&](const UpdateFeed&,int){ ++calls; return releaseList({}); }; { UpdateChecker d(c); d.check(true); expect(calls==2 && d.state().phase==UpdatePhase::current); }
	});
	t.test("update checker is due a day after its last answer, by the clock",[]{
		UpdateConfig c; c.installedVersion="1.9.0"; int64_t clock=1000000; c.now=[&]{ return clock; }; bool offline=true; const int64_t day=24LL*60*60*1000;
		c.fetch=[&](const UpdateFeed&,int)->std::string{ if (offline) throw FeedUnavailable("offline"); return releaseList({}); };
		UpdateChecker a(c); expect(a.due()); a.check(false); expect(a.due(),"a failed check is tried again");
		offline=false; a.check(false); expect(!a.due()); clock+=day-1; expect(!a.due()); clock+=1; expect(a.due()); a.check(false); expect(!a.due());
	});
	t.test("update checker reports an unreachable feed only when asked",[]{
		UpdateConfig c; c.installedVersion="1.9.0"; c.fetch=[](const UpdateFeed&,int)->std::string{ throw FeedUnavailable("offline"); };
		UpdateChecker a(c); a.check(false); expect(a.state().phase==UpdatePhase::idle); a.check(true); expect(a.state().phase==UpdatePhase::unreachable);
	});
	t.test("update checker: a manual check joins a running one",[]{
		UpdateConfig c; c.installedVersion="1.9.0"; std::mutex m; std::condition_variable cv; bool started=false, release=false; int calls=0;
		c.fetch=[&](const UpdateFeed&,int){ std::unique_lock<std::mutex> lock(m); ++calls; started=true; cv.notify_all(); cv.wait(lock,[&]{ return release; }); return releaseList({releaseJson("windows-v1.10.0","1.10.0")}); };
		UpdateChecker a(c); std::thread quiet([&]{ a.check(false); });
		{ std::unique_lock<std::mutex> lock(m); cv.wait(lock,[&]{ return started; }); }
		a.check(true); expect(calls==1 && a.state().phase==UpdatePhase::checking,"the second request must not start another fetch");
		{ std::lock_guard<std::mutex> lock(m); release=true; } cv.notify_all(); quiet.join();
		expect(a.state().phase==UpdatePhase::available);
	});
	t.test("update install refuses while a display change is pending and never launches setup",[]{
		auto dir=temp(); auto app=temp(); write(app/L"DisplayMind.exe","x"); UpdateConfig c; c.installedVersion="1.9.0"; c.dataFolder=dir; c.installDirectory=app; c.runningExecutable=app/L"DisplayMind.exe"; bool launched=false, quit=false; c.launch=[&](const fs::path&,const std::vector<std::wstring>&){ launched=true; }; c.quit=[&]{ quit=true; };
		c.fetch=[](const UpdateFeed&,int){ return releaseList({releaseJson("windows-v1.10.0","1.10.0")}); };
		UpdateChecker a(c); a.check(true); write(dir/L"pending-change.json","{}"); a.install();
		auto s=a.state(); expect(s.phase==UpdatePhase::failed && s.message.find("waiting")!=std::string::npos && s.update && !launched && !quit);
	});
	t.test("update install refuses a copy the setup program did not install",[]{
		auto app=temp(); auto elsewhere=temp(); UpdateConfig c; c.installedVersion="1.9.0"; c.dataFolder=temp(); c.installDirectory=app; c.runningExecutable=elsewhere/L"DisplayMind.exe"; bool launched=false; c.launch=[&](const fs::path&,const std::vector<std::wstring>&){ launched=true; };
		c.fetch=[](const UpdateFeed&,int){ return releaseList({releaseJson("windows-v1.10.0","1.10.0")}); };
		UpdateChecker a(c); a.check(true); a.install(); auto s=a.state(); expect(s.phase==UpdatePhase::failed && s.message.find("not installed")!=std::string::npos && !launched);
	});
	t.test("update install needs an offer and ignores a second call while installing",[]{
		UpdateConfig c; c.installedVersion="1.9.0"; c.fetch=[](const UpdateFeed&,int){ return releaseList({}); };
		UpdateChecker a(c); a.install(); expect(a.state().phase==UpdatePhase::idle); a.check(true); a.install(); expect(a.state().phase==UpdatePhase::current);
	});
}
