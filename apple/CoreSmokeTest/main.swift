// Calls the Rust core through the UniFFI bindings: a fresh data folder (removed
// at the end), keychain service "fxmp-native-test" (nothing is written to it).
// Exits 1 on any failure. Built and run by run.sh.

import Foundation

final class Sink: EventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    func event(name: String, json: String) {
        lock.lock()
        names.append(name)
        lock.unlock()
        guard (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) != nil else {
            fail("event \(name): payload is not JSON: \(json)")
        }
    }

    func alert(text: String) { print("alert: \(text)") }
    func notify(title: String, body: String) { print("notify: \(title): \(body)") }
    func setAutostart(enabled: Bool) -> String? { enabled ? "no login item in the smoke test" : nil }

    var received: [String] {
        lock.lock()
        defer { lock.unlock() }
        return names
    }
}

struct Settings: Decodable {
    let language: String
    let volume: Double
    let libraries: [AnyDecodable]
}

struct AnyDecodable: Decodable {}

struct Library: Decodable {
    struct Source: Decodable {
        struct Server: Decodable { let host: String }
        let type: String
        let primary: Server?
    }
    let id: Int64
    let name: String
    let enabled: Bool
    let source: Source
    let tracks: Int
}

struct Genre: Decodable {
    let key: String
    let display: String
    let count: Int
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    removeDataDir()
    exit(1)
}

func check(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
    print("ok   \(message)")
}

func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
    do {
        return try JSONDecoder().decode(type, from: Data(json.utf8))
    } catch {
        fail("cannot decode \(T.self) from \(json): \(error)")
    }
}

let dataDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("fxmp-native-test-\(UUID().uuidString)")
func removeDataDir() { try? FileManager.default.removeItem(at: dataDir) }
let service = "fxmp-native-test"

// The Tauri app's keychain service is refused before anything starts.
do {
    _ = try FxmpCore(config: CoreConfig(dataDir: dataDir.path, keychainService: "fxmp"), sink: Sink())
    fail("keychain service \"fxmp\" was accepted")
} catch FxmpError.InvalidArgument(let message) {
    check(true, "service \"fxmp\" refused: \(message)")
} catch {
    fail("unexpected error for service \"fxmp\": \(error)")
}

let sink = Sink()
let core: FxmpCore
do {
    core = try FxmpCore(config: CoreConfig(dataDir: dataDir.path, keychainService: service), sink: sink)
} catch {
    fail("start: \(error)")
}
print("started in \(dataDir.path)")

do {
    let settingsJson = try core.settings()
    let settings = decode(Settings.self, settingsJson)
    check(!settings.language.isEmpty, "settings: language \"\(settings.language)\", volume \(settings.volume)")
    check(settings.libraries.isEmpty, "settings: no further libraries")

    // Only the first library (id 1), with no server set up yet.
    let libraries = decode([Library].self, try core.libraries())
    check(libraries.count == 1 && libraries[0].id == 1, "libraries: \(libraries.count), id \(libraries.first?.id ?? 0)")
    check(libraries[0].source.primary?.host == "", "first library: no server set up")

    let genres = decode([Genre].self, try core.genres())
    check(genres.isEmpty, "genres: \(genres.count)")

    let status = try core.connectionStatus()
    check(status == "null", "connection status: \(status)")

    let scan = try core.scanStatus()
    check(scan.hasPrefix("{"), "scan status: \(scan)")

    let nowPlaying = try core.nowPlaying()
    check(nowPlaying == "null", "now playing: \(nowPlaying)")

    let page = try core.playlist(offset: 0, limit: 50, filterJson: nil)
    check(page.hasPrefix("{"), "playlist: \(page)")

    do {
        try core.saveSettings(settingsJson: "{", primaryPassword: nil, secondaryPassword: nil)
        fail("broken settings JSON was accepted")
    } catch FxmpError.InvalidArgument(let message) {
        check(true, "broken JSON refused: \(message)")
    }

    let devices = decode([String].self, try core.devices())
    check(true, "devices: \(devices.count)")

    let hint = try core.playlistExportHint()
    check(hint.contains("\"file_stem\""), "export hint: \(hint)")

    let missing = try core.testFolder(path: dataDir.appendingPathComponent("no-such-folder").path)
    check(missing == "\"missing\"", "a missing folder: \(missing)")
    check(try core.testFolder(path: dataDir.path) == "\"ok\"", "the data folder reads")

    try core.setNotify(on: true)
    check(try core.settings().contains("\"notify\":true"), "notify saved")
    try core.setMini(on: true)
    check(try core.settings().contains("\"mini\":true"), "mini player saved")
    try core.setMini(on: false)
    check(try core.settings().contains("\"mini\":false"), "mini player off saved")
    do {
        try core.setAutostart(on: true)
        fail("start at login was saved although the sink refused it")
    } catch FxmpError.Failed(let message) {
        check(try core.settings().contains("\"autostart\":false"), "a refused login item is not saved: \(message)")
    }

    // Artists, Unreadable, the playlist's filters, genre merges, the danger zone.
    check(try core.artists() == "[]", "artists: none")
    check(try core.albums(artist: "Nobody") == "[]", "albums of an unknown artist: none")
    check(try core.albumTracks(artist: "Nobody", album: "None") == "[]", "tracks of an unknown album: none")
    check(try core.unreadableCount() == 0 && core.unreadable() == "[]", "unreadable: none")
    try core.retryUnreadable(id: nil)
    check(true, "retry all unreadable")
    let facets = try core.playlistFacets()
    check(facets.contains("\"genres\":[]") && facets.contains("\"unknown_year\""), "playlist facets: \(facets)")
    check(try core.playlistAdd(ids: [12345], at: .end) == 0, "an unknown track is not added")
    check(try core.playlistAddAlbum(artist: "Nobody", album: "None", at: .next) == 0, "an unknown album adds nothing")
    do {
        try core.playlistPlayFiltered(filterJson: #"{"text":"nothing matches"}"#)
        fail("an empty filtered playlist was played")
    } catch FxmpError.Failed(let message) {
        check(true, "nothing to play filtered: \(message)")
    }
    let known = try core.knownGenres()
    check(known.contains("Rock"), "known genres: \(known.count)")
    do {
        try core.mergeGenre(fromKey: "_tag:x", intoDisplay: "No such genre")
        fail("a merge into an unknown genre was accepted")
    } catch FxmpError.Failed(let message) {
        check(true, "a merge needs a known genre: \(message)")
    }
    try core.mergeGenre(fromKey: "_tag:x", intoDisplay: "Rock")
    check(true, "merge into a known genre")
    check(try core.currentSongText() == nil, "no current song to copy")
    try core.setRestoreRate(on: false)
    check(try core.settings().contains("\"restore_rate\":false"), "restore rate saved")
    let reset = try core.resetSettings(forgetServers: false)
    check(reset.contains("\"restore_rate\":true") && reset.contains("\"notify\":false"), "settings reset to defaults")
    try core.clearLibrary()
    check(try core.genres() == "[]", "library cleared")

    try core.shutdown()
    check(FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("catalog.db").path),
          "catalog.db in the data folder")
    print("events: \(sink.received)")
} catch {
    fail("\(error)")
}
removeDataDir()
print("PASS")
exit(0)
