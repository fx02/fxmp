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

if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
print("PASS")
