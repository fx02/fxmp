// Tests of the pure Swift logic (Sources/Logic) against the real locale files.
// Built and run by run.sh; exits 1 on any failure.

import Foundation

var failures = 0

func expect(_ actual: String, _ expected: String, _ what: String) {
    if actual == expected {
        print("ok   \(what)")
    } else {
        failures += 1
        print("FAIL \(what)\n     got:      \(actual)\n     expected: \(expected)")
    }
}

func expectTrue(_ condition: Bool, _ what: String) {
    expect(condition ? "true" : "false", "true", what)
}

let locales = URL(fileURLWithPath: CommandLine.arguments[1])
let en = L10n(lang: "en", folder: locales)
let hr = L10n(lang: "hr", folder: locales)

// Translation
expect(en.t("conn.retry"), "Retry", "a plain text")
expect(en.t("no.such.key"), "no.such.key", "a missing key is the key")
expect(en.t("scan.files", ["n": 1]), "1 file", "English one")
expect(en.t("scan.files", ["n": 12340]), "12\u{00A0}340 files", "English other, grouped")
expect(hr.t("scan.files", ["n": 3]), "3 datoteke", "Croatian few")
expect(hr.t("scan.files", ["n": 11]), "11 datoteka", "Croatian 11 is other")
expect(hr.t("scan.files", ["n": 21]), "21 datoteka", "Croatian 21 is one")
expect(L10n.pluralCategory("hr", 22), "few", "Croatian 22 is few")
expect(L10n.pluralCategory("hr", 12), "other", "Croatian 12 is other")
expect(L10n.formatCount(999), "999", "no group under 1000")
expect(L10n.formatCount(1_234_567), "1\u{00A0}234\u{00A0}567", "two groups")
expect(L10n(lang: "hr", dict: [:], fallback: ["a": "A {x}"]).t("a", ["x": "b"]), "A b", "falls back to English")
expectTrue(!hr.t("conn.retry").isEmpty && hr.t("conn.retry") != "conn.retry", "Croatian file loads")

// Decoding
let npJson = """
{"id":7,"artist":"A","title":"T","album":"Al","year":1991,"genre_display":"Rock","paused":false,"duration_ms":125000}
"""
let np = try! JSON.decode(NowPlaying.self, npJson)
expect("\(np.genreDisplay) \(np.durationMs ?? 0) \(np.year ?? 0)", "Rock 125000 1991", "now-playing decodes")
expectTrue(JSON.optional(NowPlaying.self, "null") == nil, "null is nil")
expect(JSON.string("\"ok\"") ?? "", "ok", "a JSON string")

let libsJson = """
[{"id":1,"name":"","enabled":true,"source":{"type":"smb","primary":{"host":"10.0.0.5","share":"Music","root":"MP3","username":"u","domain":null,"enabled":true},"secondary":null},"location":"smb://10.0.0.5/Music/MP3","tracks":12},
 {"id":2,"name":"","enabled":false,"source":{"type":"local","path":"/Volumes/Disk/Music"},"location":"/Volumes/Disk/Music","tracks":0}]
"""
let libs = try! JSON.decode([LibraryInfo].self, libsJson)
expect("\(libs.count) \(libs[1].enabled)", "2 false", "libraries decode")
expect(Texts.libraryName(LibraryNaming(id: 1, name: "", source: libs[0].source), en), "Main server", "first library's name")
expect(Texts.libraryName(LibraryNaming(id: 2, name: "", source: libs[1].source), en), "Music", "local folder's name")
expect(Texts.libraryName(LibraryNaming(id: 3, name: "", source: .smb(primary: ServerConfig(host: "nas"), secondary: nil)), en),
       "nas", "SMB host as name")
expect(Texts.libraryName(LibraryNaming(id: 4, name: "  ", source: nil), en), "Library 4", "a number")

let encoded = try! JSON.encode(Library(id: 0, name: "x", enabled: true,
                                       source: .smb(primary: ServerConfig(host: "h", share: "s"), secondary: nil)))
let back = try! JSONSerialization.jsonObject(with: Data(encoded.utf8)) as! [String: Any]
let source = back["source"] as! [String: Any]
expect("\(source["type"]!) \((source["primary"] as! [String: Any])["host"]!) \(source["secondary"] is NSNull)",
       "smb h true", "a library encodes as the core expects")

// Connection status
func status(_ json: String) -> StatusPayload { try! JSON.decode(StatusPayload.self, json) }
let auth = status("""
{"status":"auth","libraries":[{"id":1,"name":"","status":"auth","failed":{"which":"primary","host":"nas","share":"Music","root":"/MP3/","username":"zz"}},{"id":2,"name":"","status":"ok"}]}
""")
expect(Texts.connStatusText(auth, en), "nas refused the password for zz", "auth names host and user")
expectTrue(Texts.isProblem(auth), "auth is a problem")
expectTrue(Texts.isConnecting(nil), "no answer yet is connecting")
expectTrue(!Texts.isConnecting(auth), "a wrong password is not connecting")
let notFound = status("""
{"status":"notfound","libraries":[{"id":1,"name":"","status":"notfound","failed":{"which":"primary","host":"nas","share":"/Music","root":"/MP3/","username":"zz"}}]}
""")
expect(Texts.connStatusText(notFound, en), "Not found on the server: smb://nas/Music/MP3", "notfound names the address")
let unreachable = status("""
{"status":"unreachable","libraries":[{"id":2,"name":"","status":"unreachable"}]}
""")
expect(Texts.connStatusText(unreachable, en, known: libs), "Cannot connect to /Volumes/Disk/Music",
       "unreachable uses the known location")
expect(Texts.connStatusText(unreachable, en), "Cannot connect to the music share", "unreachable without anything known")
let twice = status("""
{"status":"timeout","libraries":[{"id":1,"name":"","status":"timeout","failed":{"which":"primary","host":"a","share":"","root":"","username":""}},{"id":3,"name":"","status":"timeout","failed":{"which":"primary","host":"a","share":"","root":"","username":""}},{"id":4,"name":"","status":"ok"}]}
""")
expect(Texts.connStatusText(twice, en), "a does not answer", "the same text once")
let secondary = status("""
{"status":"secondary","libraries":[{"id":1,"name":"","status":"secondary","failed":{"which":"primary","host":"a","share":"","root":"","username":""}}]}
""")
expect(Texts.connStatusText(secondary, en), "Connected to the backup server", "secondary overall is its plain text")
expectTrue(!Texts.isProblem(secondary), "secondary is no problem")
expect(Texts.connStatusText(nil, en), "", "no status, no text")

// Scan
let progress = try! JSON.decode(ScanProgress.self, """
{"seen":1500,"read":10,"failed":2,"current":"x","library":{"id":2,"name":"Disk"},"library_index":2,"library_count":3}
""")
expect(Texts.scanProgressText(progress, en), "Disk (2/3): Scanning… 1\u{00A0}500 files (unreadable: 2)", "scan progress")
expect(Texts.scanProgressText(nil, en), "Scanning… listing files", "listing")
let done = try! JSON.decode(ScanDone.self, """
{"ok":true,"cancelled":false,"cancel_reason":null,"error":null,"total":3,"read":3,"unchanged":0,"failed":0,"removed":0,"skipped_dirs":1,"offline":[{"id":2,"name":"","error":"x"}],"from_backup":[],"looks_empty":[]}
""")
expect(Texts.scanDoneText(done, en),
       "Library refreshed: 3 files. New or changed: 3, unreadable: 0, removed: 0. 1 folder could not be read; its tracks were kept. Not reachable, their tracks were kept: Library 2.",
       "scan done")

// Search
expect(foldForSearch(" Škoda Đurđa "), "skoda durda", "fold for search")

// Time
expect(Texts.formatTime(65_000), "1:05", "m:ss")
expect(Texts.formatTime(3_725_000), "1:02:05", "h:mm:ss")
expect(Texts.positionText(83_000, 296_000), "1:23 / 4:56", "position / length")
expect(Texts.positionText(5_000, 3_600_000), "0:00:05 / 1:00:00", "hours when the track is that long")
expect(Texts.positionText(5_000, nil), "0:05", "no length")
expect(Texts.trackLabel(artist: "A ", title: "T", year: 1991), "A – T (1991)", "track label")
expect(Texts.trackLabel(artist: "", title: "", year: nil), "—", "nothing")

// Settings, banned tracks, export
let settings = try! JSON.decode(AppSettings.self, """
{"primary":{"host":""},"volume":0.5,"device":null,"crossfade_enabled":true,"crossfade_secs":5,"normalize":false,"fill_speakers":true,"notify":true,"autostart":false,"language":"hr","resume_autoplay":false,"close_to_tray":true,"mini":false}
""")
expect("\(settings.crossfadeSecs) \(settings.notify) \(settings.device ?? "-")", "5 true -", "settings decode")
let banned = try! JSON.decode([BannedTrack].self, """
[{"id":3,"artist":"","title":"","year":null,"rel_path":"Rock/x.mp3"},{"id":4,"artist":"A","title":"T","year":1990,"rel_path":"y.mp3"}]
""")
expect(Texts.bannedLabel(banned[0]), "Rock/x.mp3", "an untagged banned track shows its path")
expect(Texts.bannedLabel(banned[1]), "A – T (1990)", "a banned track's label")
let merges = try! JSON.decode([GenreMerge].self, #"[{"from_key":"house","from":"House","into":"Electronic"}]"#)
expect("\(merges[0].fromKey) \(merges[0].from) \(merges[0].into)", "house House Electronic", "a genre merge decodes")
let hint = try! JSON.decode(ExportHint.self, #"{"file_stem":"Rock","music_folder":"F/MP3/","default_dir":null}"#)
expect("\(hint.fileStem) \(hint.musicFolder) \(hint.defaultDir == nil)", "Rock F/MP3/ true", "export hint decodes")
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let day = Date(timeIntervalSince1970: 1_797_930_303)
expect(Texts.exportFileName("Rock", day, calendar: utc), "Rock 2026-12-22.m3u8", "export file name")
expect(Texts.exportFileName("", day, calendar: utc), "Playlist 2026-12-22.m3u8", "export file name without a stem")
expect(hr.t("playlist.exported", ["n": 3, "path": "/x.m3u8"]).contains("/x.m3u8") ? "ok" : "no", "ok", "export result names the path")

expect(Texts.libraryLocation(libs[0], en), "smb://10.0.0.5/Music/MP3", "an SMB library's location")
let unset = try! JSON.decode(LibraryInfo.self, """
{"id":1,"name":"","enabled":true,"source":{"type":"smb","primary":{"host":"","share":"","root":"","username":"","domain":null,"enabled":true},"secondary":null},"location":"smb:///","tracks":0}
""")
expect(Texts.libraryLocation(unset, en), "No server set up", "no server instead of smb:///")

let audio = try! JSON.decode(AudioPayload.self, #"{"volume":0.25,"device":null}"#)
expectTrue(audio.volume == 0.25 && audio.device == nil, "audio-changed decodes the device")

// Notification, devices, moves, About
let note = Texts.notificationText(np)
expect("\(note.title)|\(note.body)", "A – T|1991", "track notification")
let devices = Texts.deviceChoices(["Speakers", "USB DAC"], saved: "AirPods", en)
expect(devices.map { $0.title }.joined(separator: ", "), "System default, Speakers, USB DAC, AirPods (not connected)",
       "a saved device that is gone stays listed")
expectTrue(devices[0].name == nil && devices[3].name == "AirPods", "device names")
expect("\(Texts.deviceChoices(["Speakers"], saved: "Speakers", en).count)", "2", "a connected saved device once")
expect("\(Texts.moveTarget(index: 0, up: true, count: 3).map(String.init) ?? "nil")", "nil", "the first entry cannot go up")
expect("\(Texts.moveTarget(index: 2, up: false, count: 3).map(String.init) ?? "nil")", "nil", "the last cannot go down")
expect("\(Texts.moveTarget(index: 1, up: false, count: 3).map(String.init) ?? "nil")", "2", "down by one")
expect(Texts.aboutLines(version: "0.1.9", commit: "abc1234", date: "2026-12-23", en).joined(separator: " | "),
       "Version 0.1.9 | Build abc1234, 2026-12-23", "About lines")
expect(Texts.aboutLines(version: "0.1.9", commit: nil, date: nil, hr).joined(separator: " | "),
       "Verzija 0.1.9", "About without build details")

// Menus: every key the app menu uses exists in both languages
for key in ["appmenu.about", "appmenu.hide", "appmenu.hide_others", "appmenu.show_all", "appmenu.edit", "appmenu.undo",
            "appmenu.redo", "appmenu.cut", "appmenu.copy", "appmenu.paste", "appmenu.select_all", "appmenu.window",
            "appmenu.minimize", "appmenu.zoom", "appmenu.close", "appmenu.bring_all"] {
    expectTrue(en.t(key) != key && hr.t(key) != key && en.t(key) != hr.t(key), "menu text \(key)")
}

// Start at login: the Tauri app's LaunchAgent (fxmp.plist), taken over
let agents = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fxmp-loginitem-\(UUID().uuidString)")
let exe = "/Applications/fxmp.app/Contents/MacOS/fxmp"
try! LoginItem.set(true, executable: exe, agentsFolder: agents)
let agentFile = LoginItem.file(in: agents)
expect(agentFile.lastPathComponent, "fxmp.plist", "the LaunchAgent is the one the Tauri app wrote")
let agent = try! PropertyListSerialization.propertyList(from: Data(contentsOf: agentFile), format: nil) as! [String: Any]
expect((agent["ProgramArguments"] as! [String]).joined(separator: "|"), exe + "|--autostart", "it starts this app at login")
expectTrue(agent["RunAtLoad"] as? Bool == true && agent["Label"] as? String == "fxmp", "label and RunAtLoad")
expectTrue(!LoginItem.isStale(executable: exe, agentsFolder: agents), "the same app is not stale")
expectTrue(LoginItem.isStale(executable: "/elsewhere/fxmp", agentsFolder: agents), "a moved app is stale")
try! LoginItem.set(false, executable: exe, agentsFolder: agents)
expectTrue(!FileManager.default.fileExists(atPath: agentFile.path), "off removes it")
try! LoginItem.set(false, executable: exe, agentsFolder: agents)
expectTrue(!LoginItem.isStale(executable: exe, agentsFolder: agents), "nothing to rewrite without a file")
expectTrue(LoginItem.isAutostartLaunch(["/x", "--autostart"]) && !LoginItem.isAutostartLaunch(["/x"]), "the login argument")
// The file the Tauri autostart plugin writes (auto-launch's format) is kept as it is.
let tauriAgent = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
  <dict>
  <key>Label</key>
  <string>fxmp</string>
  <key>AssociatedBundleIdentifiers</key>
  <array></array>
  <key>ProgramArguments</key>
  <array><string>\(exe)</string><string>--autostart</string></array>
  <key>RunAtLoad</key>
  <true/>
  </dict>
</plist>
"""
try! FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
try! tauriAgent.write(to: agentFile, atomically: true, encoding: .utf8)
let former = LoginItem.file(in: agents, label: "hr.pvt.fxmp.native")
try! LoginItem.plist(executable: "/Applications/fxmp native.app/Contents/MacOS/fxmp").write(to: former)
expect(try! LoginItem.refresh(enabled: true, executable: exe, agentsFolder: agents).joined(separator: ","),
       "removed hr.pvt.fxmp.native", "on: the Tauri app's item is kept, an earlier native build's removed")
expect(try! String(contentsOf: agentFile), tauriAgent, "the Tauri app's item is unchanged")
expect(try! LoginItem.refresh(enabled: true, executable: "/Users/x/Applications/fxmp.app/Contents/MacOS/fxmp",
                              agentsFolder: agents).joined(separator: ","), "wrote fxmp", "on: a moved app rewrites it")
expect(try! LoginItem.refresh(enabled: true, executable: "/Users/x/Applications/fxmp.app/Contents/MacOS/fxmp",
                              agentsFolder: agents).joined(separator: ","), "", "on and current: nothing changes")
expect(try! LoginItem.refresh(enabled: false, executable: exe, agentsFolder: agents).joined(separator: ","),
       "removed fxmp", "off: the item is removed")
expect(try! LoginItem.refresh(enabled: false, executable: exe, agentsFolder: agents).joined(separator: ","),
       "", "off and absent: nothing changes")
expect(try! LoginItem.refresh(enabled: true, executable: exe, agentsFolder: agents).joined(separator: ","),
       "wrote fxmp", "on and absent: written")
try? FileManager.default.removeItem(at: agents)

// One fxmp per data folder
let lockFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fxmp-lock-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: lockFolder, withIntermediateDirectories: true)
var firstLock = InstanceLock(folder: lockFolder)
expectTrue(firstLock != nil, "the first instance takes the lock")
expect(InstanceLock.holder(in: lockFolder).map(String.init) ?? "", String(getpid()), "and writes its process id")
expectTrue(InstanceLock(folder: lockFolder) == nil, "a second one does not get it")
firstLock = nil
expectTrue(InstanceLock(folder: lockFolder) != nil, "free again once the first ends")
try? FileManager.default.removeItem(at: lockFolder)

// Artists
expect(Texts.limitMatches(["Abba", "Đorđe", "ACDC"], "dj", limit: 5).items.joined(separator: ","), "",
       "no match")
let matched = Texts.limitMatches(["Abba", "Đorđe Balašević", "ACDC", "Dorian"], "dor", limit: 1)
expect("\(matched.items.joined(separator: ",")) \(matched.total)", "Đorđe Balašević 2", "limited matches and their total")
expect(Texts.albumLabel(Album(name: "X", year: 1999), en), "X (1999)", "album with year")
expect(Texts.albumLabel(Album(name: "", year: nil), en), "(no album)", "unknown album")
let albumTrack = try! JSON.decode([AlbumTrack].self, """
[{"id":5,"track_no":3,"artist":"A","title":"T","year":2001,"duration_ms":1000},{"id":6,"track_no":null,"artist":"B","title":"U","year":null,"duration_ms":null}]
""")
expect(Texts.albumTrackLabel(albumTrack[0], artist: "A"), "3. T (2001)", "an album track leaves out the album's artist")
expect(Texts.albumTrackLabel(albumTrack[1], artist: "A"), "B – U", "a guest artist is named")

// Unreadable
let unreadable = try! JSON.decode([UnreadableRow].self, """
[{"id":1,"path":"smb://nas/M/a b.mp3","url":"smb://nas/M/a%20b.mp3","code":"timeout","message":"slow","fail_count":2,"at":0,"excluded":true,"artist":"A","title":"T","year":null},
 {"id":2,"path":"/x.mp3","url":"file:///x.mp3","code":"weird","message":null,"fail_count":1,"at":null,"excluded":false,"artist":"","title":"x","year":null}]
""")
expect(Texts.copyAllText(unreadable, en),
       "smb://nas/M/a%20b.mp3\tThe server did not answer in time (slow)\nfile:///x.mp3\tUnknown reason", "copy all")
expect(Texts.unreadableMeta(unreadable[0], en),
       "The server did not answer in time · failed 2 times · skipped until the next refresh", "unreadable meta line")
expect(Texts.unreadableTabLabel(0, en), "Unreadable", "tab without a count")
expect(Texts.unreadableTabLabel(3, hr), hr.t("tabs.unreadable_n", ["n": 3]), "tab with a count")
expectTrue(Texts.formatWhen(1_797_930_303, lang: "en", timeZone: TimeZone(identifier: "UTC")!).contains("2026"), "a date")
expect(Texts.formatWhen(nil, lang: "en"), "", "no date")

// Playlist filters
expectTrue(QueueFilter.make(text: " ", genres: [], from: nil, to: nil, unknownYear: false) == nil, "an empty filter is nil")
let filterJson = QueueFilter.make(text: " x ", genres: ["rock"], from: 2000, to: nil, unknownYear: true)!.json
let filterObject = try! JSONSerialization.jsonObject(with: Data(filterJson.utf8)) as! [String: Any]
expect("\(filterObject["text"]!) \(filterObject["genres"]!) \(filterObject["years"]!) \(filterObject["unknown_year"]!)"
       .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: " ", with: ""),
       "x(rock)(2000,9999)1", "a filter encodes as the core expects")
expect(QueueFilter.make(text: "", genres: [], from: 2010, to: 1990, unknownYear: false)!.json, #"{"years":[1990,2010]}"#,
       "a reversed year range is put in order")
let facets = try! JSON.decode(PlaylistFacets.self, """
{"genres":[{"key":"rock","display":"Rock","count":3},{"key":"_none","display":"Unknown","count":1}],"years":[{"year":1990,"count":2}],"unknown_year":2}
""")
let facetGenres = Texts.facetGenres(facets, hr)
expect(facetGenres[1].display, hr.t("genres.unknown"), "Unknown in the app's language")
expect(Texts.genresSummary([], facetGenres, en), "All genres", "no genre chosen")
expect(Texts.genresSummary(["rock"], facetGenres, en), "Rock", "one genre")
expect(Texts.genresSummary(["rock", "_none"], facetGenres, en), "2 genres", "several genres")

// Genre merges
let present = [Genre(key: "rock", display: "Rock", count: 1), Genre(key: "_tag:x", display: "X", count: 1),
               Genre(key: "pop", display: "Pop", count: 1), Genre(key: "_none", display: "Unknown", count: 1)]
expect(Texts.mergeChoices(known: ["Pop", "Rock", "Polka"], genres: present, fromKey: "_tag:x", query: "").joined(separator: ","),
       "Pop,Rock", "genres with tracks first")
expect(Texts.mergeChoices(known: ["Pop", "Rock", "Polka"], genres: present, fromKey: "rock", query: "po").joined(separator: ","),
       "Pop,Polka", "then the other known genres while searching")

// Genre sections
let sectionInput = [Genre(key: "_none", display: "Unknown", count: 4), Genre(key: "rock", display: "Rock", count: 1),
                    Genre(key: "_tag:x", display: "X", count: 2), Genre(key: "pop", display: "Pop", count: 3)]
let sectionRows = Texts.genreRows(Texts.genreView(sectionInput, hr), hr)
expect(sectionRows.map { row -> String in
    switch row {
    case let .genre(genre): return genre.display
    case let .heading(text): return "[\(text)]"
    }
}.joined(separator: ","), "Rock,Pop,[\(hr.t("genres.unsupported"))],X,\(hr.t("genres.unknown"))",
       "known genres, then the heading, tag names and Unknown")
expectTrue(hr.t("genres.unsupported") != "genres.unsupported", "the heading is translated")
expectTrue(Texts.genreRows([sectionInput[1], sectionInput[3]], en).count == 2, "no heading without unsupported genres")
expectTrue(Texts.genreRows([sectionInput[0], sectionInput[2]], en).count == 2, "no heading without known genres")
expectTrue(Texts.genreRows(sectionInput, en)[2].genre == nil, "the heading is no genre")

// Settings: restore the sample rate
let settingsRate = try! JSON.decode(AppSettings.self, """
{"volume":1,"device":null,"crossfade_enabled":false,"crossfade_secs":5,"normalize":false,"fill_speakers":true,"notify":true,"autostart":false,"language":"en","resume_autoplay":false,"close_to_tray":true,"restore_rate":false}
""")
expectTrue(settingsRate.restoreRate == false && settings.restoreRate == nil, "restore_rate decodes, absent is nil")
for key in ["tray.copy_current", "menu.copy_song", "menu.copied", "menu.play_next", "menu.add_to_end", "menu.play_album",
            "albums.more", "genres.add_to_playlist", "genres.merge_into", "merge.title", "merge.button", "merge.done",
            "settings.restore_rate", "settings.danger", "settings.reset", "settings.clear", "playlist.play_filtered",
            "playlist.new", "playlist.new_title", "playlist.manual_hint", "unreadable.hint", "artists.search"] {
    expectTrue(en.t(key) != key && hr.t(key) != key, "text \(key)")
}

// Slider styles (Settings → Sliders)
expect(SliderStyle.allCases.map { $0.rawValue }.joined(separator: ","), "classic,thin,thick,split,pill",
       "the web UI's choices, in its order")
expect(SliderStyle(stored: "split").rawValue, "split", "a stored style")
expect(SliderStyle(stored: "fancy").rawValue, "classic", "an unknown style is Classic")
expect(SliderStyle(stored: nil).rawValue, "classic", "no style is Classic")
for style in SliderStyle.allCases {
    expectTrue(en.t(style.labelKey) != style.labelKey && hr.t(style.labelKey) != style.labelKey, "text \(style.labelKey)")
}
for key in ["settings.sliders", "player.mini"] {
    expectTrue(en.t(key) != key && hr.t(key) != key, "text \(key)")
}
let lookDir = FileManager.default.temporaryDirectory.appendingPathComponent("fxmp-look-\(getpid())")
try! FileManager.default.createDirectory(at: lookDir, withIntermediateDirectories: true)
expect(LookStore.sliders(in: lookDir).rawValue, "classic", "no look file: Classic")
try! Data(#"{"skin":"night"}"#.utf8).write(to: lookDir.appendingPathComponent("look.json"))
try! LookStore.setSliders(.thin, in: lookDir)
expect(LookStore.sliders(in: lookDir).rawValue, "thin", "the style is kept")
expect(String(decoding: try! Data(contentsOf: lookDir.appendingPathComponent("look.json")), as: UTF8.self),
       #"{"skin":"night","sliders":"thin"}"#, "other keys of the look stay")
expect(LookStore.skin(in: lookDir).rawValue, "night", "the web UI's skin key is read")
try! LookStore.setSkin(.tonal, in: lookDir)
expect(String(decoding: try! Data(contentsOf: lookDir.appendingPathComponent("look.json")), as: UTF8.self),
       #"{"skin":"tonal","sliders":"thin"}"#, "the skin is kept with the slider style")
try! Data("not json".utf8).write(to: lookDir.appendingPathComponent("look.json"))
expect(LookStore.sliders(in: lookDir).rawValue, "classic", "a broken look file: Classic")
expect(LookStore.skin(in: lookDir).rawValue, "classic", "a broken look file: the Classic skin")
expect(PlayerSkin(stored: "neon").rawValue, "classic", "an unknown skin is Classic")
expectTrue(PlayerSkin.classic.colors == nil, "Classic keeps the window's colours")
expectTrue(PlayerSkin.allCases.allSatisfy { en.t($0.labelKey) != $0.labelKey && hr.t($0.labelKey) != $0.labelKey },
           "every skin has its name in both languages")
expectTrue(PlayerSkin.night.colors?.seek == 0xff7a59 && PlayerSkin.night.colors?.volume == 0x5cb8a4,
           "Night's slider colours from ui/style.css")
expectTrue(PlayerSkin.tonal.colors?.textBox?.fill == 0x3b5ba9 && PlayerSkin.light.colors?.textBox == nil,
           "only Tonal puts the text in a box")
expectTrue(PlayerSkin.light.colors?.playRound == true, "Light's play button is round")
expectTrue(PlayerSkin.night.colors!.isDark && !PlayerSkin.light.colors!.isDark && !PlayerSkin.tonal.colors!.isDark,
           "only Night is a dark bar")
try? FileManager.default.removeItem(at: lookDir)

let bounds = CGRect(x: 0, y: 0, width: 200, height: 24)
let thin = SliderMetrics.of(.thin, .seek)
let half = SliderLayout.of(thin, bounds: bounds, fraction: 0.5, pressed: false)
expectTrue(half.track == CGRect(x: 0, y: 9, width: 200, height: 6), "thin: a 6 pt track across the slider")
expectTrue(half.knob == CGRect(x: 91, y: 3, width: 18, height: 18), "thin: the 18 pt knob in the middle")
expectTrue(half.fillEnd == 100 && half.restStart == 100, "thin: filled up to the knob's centre")
let start = SliderLayout.of(thin, bounds: bounds, fraction: 0, pressed: false)
let end = SliderLayout.of(thin, bounds: bounds, fraction: 1, pressed: false)
expectTrue(start.knob!.minX == 0 && end.knob!.maxX == 200, "the knob stays inside the slider at both ends")
expectTrue(SliderLayout.of(thin, bounds: bounds, fraction: .nan, pressed: false) == start, "no value is the start")
expectTrue(SliderLayout.of(thin, bounds: bounds, fraction: 3, pressed: false) == end, "past the end is the end")
for x: CGFloat in [0, 37, 100, 163, 200] {
    let f = SliderLayout.fraction(atX: x, thin, minX: 0, width: 200)
    let knob = SliderLayout.of(thin, bounds: bounds, fraction: f, pressed: false).knob!
    expectTrue(abs(knob.midX - min(191, max(9, x))) < 0.001, "thin: the knob follows the pointer at \(x)")
}
let thick = SliderMetrics.of(.thick, .volume)
expectTrue(SliderLayout.of(thick, bounds: bounds, fraction: 0.3, pressed: false).knob == nil, "thick: no knob at rest")
expectTrue(SliderLayout.of(thick, bounds: bounds, fraction: 0.3, pressed: true).knob != nil, "thick: the knob while dragged")
expectTrue(SliderLayout.of(thick, bounds: bounds, fraction: 0, pressed: false).fillEnd == 0, "thick: nothing filled at 0")
expectTrue(SliderMetrics.of(.pill, .seek) == thick, "pill: the position is the thick bar")
let split = SliderLayout.of(SliderMetrics.of(.split, .seek), bounds: bounds, fraction: 0.5, pressed: false)
expectTrue(split.fillEnd == 95 && split.restStart == 105, "split: a 10 pt gap around the knob")
expectTrue(split.knob!.width == 4 && split.knob!.height == 22, "split: an upright bar")
expectTrue(SliderLayout.of(SliderMetrics.of(.split, .seek), bounds: bounds, fraction: 0.5, pressed: true).knob!.width == 2,
           "split: the bar narrows while dragged")
let pill = SliderMetrics.of(.pill, .volume)
let pillHalf = SliderLayout.of(pill, bounds: CGRect(x: 10, y: 0, width: 100, height: 30), fraction: 0.25, pressed: true)
expectTrue(pillHalf.knob == nil && pillHalf.fillEnd == 35 && pillHalf.track.height == 28, "pill: one big bar, no knob")
expectTrue(SliderLayout.fraction(atX: 60, pill, minX: 10, width: 100) == 0.5, "pill: the pointer is the value")
expectTrue(SliderMetrics.of(.classic, .seek).height < pill.height, "pill: the volume is the tallest")

// The menu bar item (src-tauri/src/tray.rs, crates/app/src/tray_click.rs)
var clicks = TrayClicks(window: 0.3)
if case let .wait(single) = clicks.click(at: 10) {
    expectTrue(!clicks.due(single, at: 10.1), "tray: no pause before the window ends")
    expectTrue(clicks.due(single, at: 10.3), "tray: one click pauses once the window passed")
    expectTrue(!clicks.due(single, at: 11), "tray: the pause only once")
} else { expectTrue(false, "tray: a first click waits") }
if case let .wait(first) = clicks.click(at: 20) {
    expectTrue(clicks.click(at: 20.15) == .double, "tray: a second quick click skips")
    expectTrue(!clicks.due(first, at: 20.3), "tray: a double click never also pauses")
    if case let .wait(third) = clicks.click(at: 20.2) {
        expectTrue(third != first && !clicks.due(third, at: 20.4) && clicks.due(third, at: 20.5),
                   "tray: a third click starts again, with its own window")
    } else { expectTrue(false, "tray: the third click waits") }
} else { expectTrue(false, "tray: a first click waits") }
if case .wait = clicks.click(at: 30), case .wait = clicks.click(at: 30.5) {
    expectTrue(true, "tray: two slow clicks are two pauses")
} else { expectTrue(false, "tray: two slow clicks are two pauses") }
expectTrue(TrayClicks.clampWindow(nil) == 0.4 && TrayClicks.clampWindow(0.1) == 0.25 &&
           TrayClicks.clampWindow(5) == 0.4 && TrayClicks.clampWindow(0.3) == 0.3, "tray: the window is clamped")

let trayGenres = (0..<35).map { Genre(key: "g\($0)", display: "G\($0)", count: 100 - $0) } +
    [Genre(key: "_tag:x", display: "X", count: 500), Genre(key: unknownGenreKey, display: "", count: 1)]
let genreMenu = TrayMenu.genreEntries(trayGenres, lastSelection: ["g33", "_tag:x"], en)
expect(genreMenu.prefix(3).map { $0.title }.joined(separator: ","), "All,G0,G1", "tray: All, then by count")
expect(genreMenu.suffix(2).map { $0.value }.joined(separator: ","), "g33,_tag:x", "tray: the last selection after the top 30")
expectTrue(genreMenu.count == 1 + 30 + 2, "tray: 30 genres besides All and the last selection")
expect(TrayMenu.genreEntries([Genre(key: unknownGenreKey, display: "", count: 3)], lastSelection: [], hr)[1].title,
       hr.t("genres.unknown"), "tray: Unknown in the app's language")
let outputs = TrayMenu.outputEntries(["Speakers"], current: "Headset", en)
expect(outputs.map { "\($0.value)\($0.checked ? "*" : "")" }.joined(separator: ","), ",Speakers,Headset*",
       "tray: default, devices, the saved one not connected, checked")
expectTrue(TrayMenu.outputEntries([], current: nil, en)[0].checked, "tray: the system default checked")
expect(TrayMenu.trackLabel(artist: nil, title: nil, year: nil, en), "Nothing playing", "tray: nothing playing")
let longLabel = TrayMenu.trackLabel(artist: String(repeating: "a", count: 50), title: String(repeating: "b", count: 50),
                                    year: 1991, en)
expectTrue(longLabel.count == 60 && longLabel.hasSuffix("… (1991)"), "tray: a long label is shortened before the year")
expect(TrayMenu.versionText(version: "0.2.0", commit: "abc1234", date: "2026-12-24"), "fxmp 0.2.0 (abc1234, 2026-12-24)",
       "tray: the version line")

// The visualization.
expect(VisualEffect.nebula.moved(by: -1).rawValue, "galaxy", "visual: before the first effect comes the last")
expect(VisualEffect.galaxy.moved(by: 1).rawValue, "nebula", "visual: after the last effect comes the first")
for effect in VisualEffect.allCases {
    expectTrue(en.t(effect.labelKey) != effect.labelKey && hr.t(effect.labelKey) != effect.labelKey,
               "visual: \(effect.rawValue) has a name in both languages")
}
let visualDir = FileManager.default.temporaryDirectory.appendingPathComponent("fxmp-visual-\(getpid())")
try! FileManager.default.createDirectory(at: visualDir, withIntermediateDirectories: true)
expectTrue(LookStore.visual(in: visualDir) == VisualSettings(), "visual: no file, the defaults")
try! LookStore.setSliders(.thin, in: visualDir)
let chosen = VisualSettings(effect: .liquid, changes: false, every: 60, rate: 30)
try! LookStore.setVisual(chosen, in: visualDir)
expectTrue(LookStore.visual(in: visualDir) == chosen, "visual: the choice is kept")
expect(LookStore.sliders(in: visualDir).rawValue, "thin", "visual: the other choices stay")
try! Data(#"{"viz_effect":"gone","viz_seconds":7,"viz_fps":500}"#.utf8)
    .write(to: visualDir.appendingPathComponent(LookStore.fileName))
expectTrue(LookStore.visual(in: visualDir) == VisualSettings(), "visual: values out of range are ignored")
try? FileManager.default.removeItem(at: visualDir)

var visualClock = VisualClock()
visualClock.step(playing: true, seconds: 10)
expectTrue(visualClock.light == 1 && visualClock.isSettled(playing: true), "visual: full light while it plays")
visualClock.step(playing: false, seconds: 0.2)
expectTrue(visualClock.light < 1 && !visualClock.isSettled(playing: false), "visual: a pause fades")
visualClock.step(playing: false, seconds: 10)
expectTrue(visualClock.isSettled(playing: false), "visual: then it is settled")
expectTrue(!VisualClock.runs(visible: true, playing: false, settled: true), "visual: nothing runs in a settled pause")
expectTrue(!VisualClock.runs(visible: false, playing: true, settled: false), "visual: nothing runs unseen")
expectTrue(VisualClock.runs(visible: true, playing: true, settled: true), "visual: it runs while it plays in view")

var visualSize = VisualSize()
let retina = visualSize.picture(for: CGSize(width: 5120, height: 2880), lowPower: false)
expectTrue(retina.width * retina.height <= VisualSize.mostPixels * 1.01, "visual: a Retina screen is bounded")
expectTrue(abs(retina.width / retina.height - 16.0 / 9) < 0.01, "visual: the shape stays")
expectTrue(visualSize.picture(for: CGSize(width: 640, height: 360), lowPower: true) == CGSize(width: 640, height: 360),
           "visual: a small view is drawn pixel for pixel")
var steps = 0
for _ in 0..<1000 where visualSize.took(0.02, rate: 60) { steps += 1 }
expectTrue(steps == VisualSize.steps.count - 1, "visual: a slow chip draws less, down to a limit")
var sharper = false
for _ in 0..<700 where visualSize.took(0.0005, rate: 60) { sharper = true }
expectTrue(sharper && visualSize.step == VisualSize.steps.count - 2, "visual: a fast one steps up again")

expectTrue(SoundPicture(Data(count: 12)) == nil, "visual: a short frame is refused")
let soundFloats: [Float] = (0..<(5 + 64 + 1024)).map { Float($0) }
let sound = soundFloats.withUnsafeBytes { SoundPicture(Data($0)) }
expectTrue(sound?.beat == 3 && sound?.bands.first == 5 && sound?.wave.first == 69 && sound?.wave.count == 1024,
           "visual: the frame's fields are where the core puts them")

if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
print("PASS")
