// The JSON payloads FxmpCore returns and emits (the web UI's, snake_case keys
// decoded with .convertFromSnakeCase). Only the fields the native app uses.

import Foundation

enum JSON {
    static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(text.utf8))
    }

    /// `nil` for the JSON `null` (and for anything that does not decode).
    static func optional<T: Decodable>(_ type: T.Type, _ text: String) -> T? {
        if text.trimmingCharacters(in: .whitespaces) == "null" { return nil }
        return try? decode(type, text)
    }

    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// A JSON string literal ("\"ok\"") as a Swift string.
    static func string(_ text: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .allowFragments)) as? String
    }
}

struct NowPlaying: Decodable, Equatable {
    let id: Int64
    let artist: String
    let title: String
    let album: String
    let year: Int?
    let genreDisplay: String
    let paused: Bool
    let durationMs: UInt64?
}

struct PositionPayload: Decodable {
    let id: Int64
    let positionMs: UInt64
    let durationMs: UInt64?
}

struct FailedServer: Decodable, Equatable {
    let which: String
    let host: String
    let share: String
    let root: String
    let username: String
}

struct LibraryStatus: Decodable {
    let id: Int64
    let name: String
    let status: String
    let failed: FailedServer?
}

struct StatusPayload: Decodable {
    let status: String
    let libraries: [LibraryStatus]
}

struct Genre: Decodable, Equatable {
    let key: String
    let display: String
    let count: Int
}

struct LibraryRef: Decodable {
    let id: Int64
    let name: String
}

struct ScanProgress: Decodable {
    let seen: Int
    let read: Int
    let failed: Int
    let current: String
    let library: LibraryRef?
    let libraryIndex: Int
    let libraryCount: Int
}

struct ScanStatus: Decodable {
    let scanning: Bool
    let progress: ScanProgress?
}

struct ScanDone: Decodable {
    let ok: Bool
    let cancelled: Bool
    let cancelReason: String?
    let error: String?
    let total: Int
    let read: Int
    let failed: Int
    let removed: Int
    let skippedDirs: Int
    let offline: [LibraryRef]
    let fromBackup: [LibraryRef]
    let looksEmpty: [LibraryRef]
}

struct PlaylistRow: Decodable {
    let index: Int
    let id: Int64
    let artist: String
    let title: String
    let year: Int?
    let durationMs: UInt64?
    let manual: Bool
    let state: String
}

struct PlaylistPage: Decodable {
    let title: String
    let count: Int
    let total: Int
    let offset: Int
    let rows: [PlaylistRow]
    let currentIndex: Int?
    /// Changes when the playlist is replaced or its order changes.
    let version: [UInt64]
}

/// A genre of the playlist's genre filter (`FacetGenre`).
struct FacetGenre: Decodable, Equatable {
    let key: String
    let display: String
    let count: Int
}

struct YearCount: Decodable, Equatable {
    let year: Int
    let count: Int
}

/// The choices for the playlist's genre and year filters (`PlaylistFacets`).
struct PlaylistFacets: Decodable {
    let genres: [FacetGenre]
    /// Oldest first.
    let years: [YearCount]
    let unknownYear: Int
}

/// An album of an artist (`Album`).
struct Album: Decodable, Equatable {
    let name: String
    let year: Int?
}

/// A track of an album (`AlbumTrack`).
struct AlbumTrack: Decodable, Equatable {
    let id: Int64
    let trackNo: Int?
    let artist: String
    let title: String
    let year: Int?
    let durationMs: UInt64?
}

/// The songs that match a search (`SongMatches`).
struct SongMatches: Decodable, Equatable {
    let songs: [AlbumTrack]
    let total: Int
}

/// The output device at a call's sample rate (`CallQuality`).
struct CallQuality: Decodable, Equatable {
    let device: String
    let khz: String
}

/// A row of the Unreadable list (`UnreadableRow`).
struct UnreadableRow: Decodable, Equatable {
    let id: Int64
    /// As read, for the eye.
    let path: String
    /// The same as a valid, percent-encoded URL, for "Copy path".
    let url: String
    let code: String?
    let message: String?
    let failCount: Int
    /// Unix seconds.
    let at: Int64?
    /// Left out of the shuffle until the next refresh.
    let excluded: Bool
    let artist: String
    let title: String
    let year: Int?
}

struct AudioPayload: Decodable {
    let volume: Float
    let device: String?
}

struct ServerConfig: Codable, Equatable {
    var host = ""
    var share = ""
    var root = ""
    var username = ""
    var domain: String?
    var enabled = true
}

enum LibrarySource: Codable, Equatable {
    case smb(primary: ServerConfig, secondary: ServerConfig?)
    case local(path: String)

    private enum Keys: String, CodingKey { case type, primary, secondary, path }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "local":
            self = .local(path: try c.decode(String.self, forKey: .path))
        default:
            self = .smb(primary: try c.decode(ServerConfig.self, forKey: .primary),
                        secondary: try c.decodeIfPresent(ServerConfig.self, forKey: .secondary))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case let .smb(primary, secondary):
            try c.encode("smb", forKey: .type)
            try c.encode(primary, forKey: .primary)
            try c.encode(secondary, forKey: .secondary)
        case let .local(path):
            try c.encode("local", forKey: .type)
            try c.encode(path, forKey: .path)
        }
    }
}

/// A library as the core saves it (`Library`).
struct Library: Codable {
    var id: Int64
    var name: String
    var enabled: Bool
    var source: LibrarySource
}

/// A library of the Libraries list (`LibraryInfo`: the library, flattened, plus
/// where it is and its track count).
struct LibraryInfo: Decodable {
    let id: Int64
    let name: String
    let enabled: Bool
    let source: LibrarySource
    let location: String
    let tracks: Int

    var library: Library { Library(id: id, name: name, enabled: enabled, source: source) }
}

/// The id of the first library, whose servers are the settings' `primary` and
/// `secondary`.
let mainLibraryId: Int64 = 1

/// The settings the native app shows outside the library forms (`Settings`).
struct AppSettings: Decodable {
    let language: String
    let volume: Float
    let device: String?
    let crossfadeEnabled: Bool
    let crossfadeSecs: Int
    let normalize: Bool
    let fillSpeakers: Bool
    let notify: Bool
    let autostart: Bool
    let resumeAutoplay: Bool
    let closeToTray: Bool
    /// The mini player (only the now-playing bar) was on.
    let mini: Bool?
    /// "Restore the headset's sample rate after calls"; on unless saved off.
    let restoreRate: Bool?
    /// While the microphone is in use: `off`, `ask`, `lower` or `pause`.
    let micDuck: String?
    /// The lowered volume, in % of the set one.
    let micLevel: Int?
    /// The apps that count (Windows only); kept as it is when saving.
    let micApps: String?
    /// The default lookup site's id, or `none`.
    let lookupService: String?
    /// The genres played last (the menu bar item's "Genre" lists them).
    let lastSelection: [String]?
}

/// A lookup site (`LookupServiceInfo`).
struct LookupService: Decodable, Equatable {
    let id: String
    let name: String
}

/// A banned track (`BannedTrack`).
struct BannedTrack: Decodable {
    let id: Int64
    let artist: String
    let title: String
    let year: Int?
    let relPath: String
}

/// A genre merge (`GenreMerge`).
struct GenreMerge: Decodable, Equatable {
    let fromKey: String
    let from: String
    let into: String
}

/// Suggestions for the export dialog (`ExportHint`).
struct ExportHint: Decodable {
    let fileStem: String
    let musicFolder: String
    let defaultDir: String?
}

/// A finished export (`Exported`).
struct Exported: Decodable {
    let count: Int
    let path: String
}
