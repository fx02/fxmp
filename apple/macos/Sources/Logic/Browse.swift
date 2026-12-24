// The web UI's rules for Artists, Unreadable, the playlist's filters and genre
// merges (ui/lib.mjs), ported.

import Foundation

/// The genre key of tracks without a usable genre name.
let unknownGenreKey = "_none"
/// Key prefix of a genre that tags name but that is not a known genre.
let tagGenrePrefix = "_tag:"

/// A row of the genre list: a genre or a section heading.
enum GenreRow: Equatable {
    case genre(Genre)
    case heading(String)

    var genre: Genre? {
        if case let .genre(genre) = self { return genre }
        return nil
    }
}

/// What the playlist's filter controls ask for: the core's `QueueFilter`.
struct QueueFilter: Encodable, Equatable {
    var text: String?
    var genres: [String]?
    var years: [Int]?
    var unknownYear: Bool?

    /// The filter, or nil when nothing is set; a year range open on one side
    /// runs from 0 or to 9999 (ui/lib.mjs queueFilter).
    static func make(text: String, genres: [String], from: Int?, to: Int?, unknownYear: Bool) -> QueueFilter? {
        var filter = QueueFilter()
        let query = text.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { filter.text = query }
        if !genres.isEmpty { filter.genres = genres }
        if from != nil || to != nil {
            let low = from ?? 0
            let high = to ?? 9999
            filter.years = [min(low, high), max(low, high)]
        }
        if unknownYear { filter.unknownYear = true }
        return filter == QueueFilter() ? nil : filter
    }

    /// As JSON for the core (snake_case keys, unset fields left out).
    var json: String { (try? JSON.encode(self)) ?? "{}" }
}

extension Texts {
    /// Names containing `query`, at most `limit` of them, and how many match.
    static func limitMatches(_ names: [String], _ query: String, limit: Int) -> (items: [String], total: Int) {
        let folded = foldForSearch(query)
        var items: [String] = []
        var total = 0
        for name in names where folded.isEmpty || foldForSearch(name).contains(folded) {
            total += 1
            if items.count < limit { items.append(name) }
        }
        return (items, total)
    }

    /// An album of the artist list: "Name (1999)", the year left out when unknown.
    static func albumLabel(_ album: Album, _ l: L10n) -> String {
        let name = album.name.isEmpty ? l.t("albums.unknown") : album.name
        guard let year = album.year, year != 0 else { return name }
        return l.t("albums.year", ["name": name, "year": String(year)])
    }

    /// A track under an album: "3. Title (1999)", the artist only when it is not
    /// the album's artist (ui/app.js trackRow).
    static func albumTrackLabel(_ track: AlbumTrack, artist: String) -> String {
        let label = trackLabel(artist: track.artist == artist ? "" : track.artist, title: track.title, year: track.year)
        guard let number = track.trackNo, number > 0 else { return label }
        return "\(number). \(label)"
    }

    /// Failure codes the core stores (crates/core/src/failure.rs).
    static let failCodes = ["not_found", "timeout", "unreachable", "decode", "unsupported", "tag", "io"]

    /// Why a file is unreadable, in words; "Unknown reason" when not recorded.
    static func reasonText(_ code: String?, _ l: L10n) -> String {
        let known = code.map { failCodes.contains($0) } ?? false
        return l.t("unreadable.reason_" + (known ? code! : "unknown"))
    }

    /// The Unreadable tab's label, with the count when there are any.
    static func unreadableTabLabel(_ n: Int, _ l: L10n) -> String {
        n > 0 ? l.t("tabs.unreadable_n", ["n": n]) : l.t("tabs.unreadable")
    }

    /// "Copy all": one line per file, "url<TAB>reason (message)".
    static func copyAllText(_ rows: [UnreadableRow], _ l: L10n) -> String {
        rows.map { row in
            let reason = reasonText(row.code, l)
            let message = row.message ?? ""
            return "\(row.url)\t" + (message.isEmpty ? reason : "\(reason) (\(message))")
        }.joined(separator: "\n")
    }

    /// Unix seconds as a medium date and short time in `lang`; "" when unknown.
    static func formatWhen(_ secs: Int64?, lang: String, timeZone: TimeZone = .current) -> String {
        guard let secs = secs, secs != 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: lang)
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(secs)))
    }

    /// The line under an unreadable file: reason · failures · when [· skipped].
    static func unreadableMeta(_ row: UnreadableRow, _ l: L10n) -> String {
        var parts = [reasonText(row.code, l), l.t("unreadable.fails", ["n": row.failCount]),
                     formatWhen(row.at, lang: l.lang)].filter { !$0.isEmpty }
        if row.excluded { parts.append(l.t("unreadable.excluded")) }
        return parts.joined(separator: " · ")
    }

    /// The playlist's genre filter label: all genres, the one chosen, or how many.
    static func genresSummary(_ selected: [String], _ genres: [FacetGenre], _ l: L10n) -> String {
        if selected.isEmpty { return l.t("playlist.genres_all") }
        if selected.count == 1 { return genres.first { $0.key == selected[0] }?.display ?? selected[0] }
        return l.t("playlist.genres_n", ["n": selected.count])
    }

    /// The facet genres as shown: "Unknown" in the app's language.
    static func facetGenres(_ facets: PlaylistFacets?, _ l: L10n) -> [FacetGenre] {
        (facets?.genres ?? []).map { genre in
            genre.key == unknownGenreKey ? FacetGenre(key: genre.key, display: l.t("genres.unknown"), count: genre.count) : genre
        }
    }

    /// The genres as shown: "Unknown" in the app's language (ui/app.js genreView).
    static func genreView(_ genres: [Genre], _ l: L10n) -> [Genre] {
        genres.map { $0.key == unknownGenreKey ? Genre(key: $0.key, display: l.t("genres.unknown"), count: $0.count) : $0 }
    }

    /// The genre list's rows: the known genres, then under "Unsupported genres"
    /// the names from the tags and Unknown; the heading only when both parts
    /// have genres (ui/app.js renderGenres, ui/lib.mjs genreSections).
    static func genreRows(_ genres: [Genre], _ l: L10n) -> [GenreRow] {
        let tag = { (g: Genre) in g.key.hasPrefix(tagGenrePrefix) }
        let known = genres.filter { $0.key != unknownGenreKey && !tag($0) }
        let rest = genres.filter(tag) + genres.filter { $0.key == unknownGenreKey }
        let heading: [GenreRow] = !known.isEmpty && !rest.isEmpty ? [.heading(l.t("genres.unsupported"))] : []
        return known.map(GenreRow.genre) + heading + rest.map(GenreRow.genre)
    }

    /// Genres that `fromKey` can be merged into, matching `query`: the known
    /// genres that have tracks (without `fromKey`), then, only while searching,
    /// the other known genres; each group sorted (ui/lib.mjs mergeChoices).
    static func mergeChoices(known: [String], genres: [Genre], fromKey: String, query: String) -> [String] {
        let folded = foldForSearch(query)
        func matches(_ name: String) -> Bool { folded.isEmpty || foldForSearch(name).contains(folded) }
        func byName(_ a: String, _ b: String) -> Bool {
            a.compare(b, options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en")) == .orderedAscending
        }
        let present = genres.filter { $0.key != unknownGenreKey && !$0.key.hasPrefix(tagGenrePrefix) }.map { $0.display }
        let from = genres.first { $0.key == fromKey }?.display
        let withTracks = present.filter { $0 != from && matches($0) }.sorted(by: byName)
        if folded.isEmpty { return withTracks }
        let taken = Set(present)
        return withTracks + known.filter { !taken.contains($0) && matches($0) }.sorted(by: byName)
    }
}
