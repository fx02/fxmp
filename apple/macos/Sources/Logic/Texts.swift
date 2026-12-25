// The web UI's wording rules (ui/lib.mjs), ported: library names, the
// connection status line, scan progress and results, times.

import Foundation

/// What a library name is made from: its own name, its id and, when known, its source.
struct LibraryNaming {
    let id: Int64
    let name: String
    let source: LibrarySource?
}

enum Texts {
    static let connStatuses = ["ok", "secondary", "unreachable", "auth", "notfound", "timeout", "noroute", "missing"]
    /// Statuses that mean the music cannot be read: shown as a problem, with Retry.
    static let connProblems = ["unreachable", "auth", "notfound", "timeout", "noroute", "missing"]

    /// "Artist – Title (1991)"; "—" when nothing plays.
    static func trackLabel(artist: String, title: String, year: Int?) -> String {
        let parts = [artist, title].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.isEmpty { return "—" }
        let label = parts.joined(separator: " – ")
        if let year = year, year != 0 { return "\(label) (\(year))" }
        return label
    }

    static func libraryName(_ lib: LibraryNaming, _ l: L10n) -> String {
        let own = lib.name.trimmingCharacters(in: .whitespaces)
        if !own.isEmpty { return own }
        if lib.id == mainLibraryId { return l.t("libraries.main") }
        switch lib.source {
        case let .local(path)?:
            if let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last { return String(last) }
        case let .smb(primary, _)?:
            let host = primary.host.trimmingCharacters(in: .whitespaces)
            if !host.isEmpty { return host }
        case nil:
            break
        }
        return l.t("libraries.number", ["id": String(lib.id)])
    }

    static func connMessage(_ status: String, _ l: L10n) -> String {
        connStatuses.contains(status) ? l.t("conn.\(status)") : ""
    }

    /// "smb://host/share/folder" of a failed server (no user, no password).
    static func serverAddress(_ f: FailedServer) -> String {
        let slashes = CharacterSet(charactersIn: "/\\")
        let parts = [f.host, f.share, f.root].map { $0.trimmingCharacters(in: slashes) }.filter { !$0.isEmpty }
        return "smb://" + parts.joined(separator: "/")
    }

    /// What is wrong with one library, in words that say what to fix.
    static func connProblem(_ lib: LibraryStatus, _ l: L10n, known: [LibraryInfo] = []) -> String {
        let f = lib.failed
        let full = known.first { $0.id == lib.id }
        let whereText = f.map(serverAddress) ?? full?.location ?? ""
        switch lib.status {
        case "auth":
            return f.map { l.t("conn.auth_to", ["user": $0.username, "host": $0.host]) } ?? connMessage("auth", l)
        case "notfound":
            return whereText.isEmpty ? connMessage("notfound", l) : l.t("conn.notfound_to", ["where": whereText])
        case "timeout":
            return f.map { l.t("conn.timeout_to", ["host": $0.host]) } ?? connMessage("timeout", l)
        case "noroute":
            return f.map { l.t("conn.noroute_to", ["host": $0.host]) } ?? connMessage("noroute", l)
        case "unreachable":
            var name = whereText
            if name.isEmpty && (full != nil || !lib.name.isEmpty) {
                let naming = (!lib.name.isEmpty || full == nil)
                    ? LibraryNaming(id: lib.id, name: lib.name, source: nil)
                    : LibraryNaming(id: full!.id, name: full!.name, source: full!.source)
                name = libraryName(naming, l)
            }
            return name.isEmpty ? connMessage("unreachable", l) : l.t("conn.unreachable_to", ["where": name])
        case "secondary":
            return f.map { l.t("conn.secondary_from", ["host": $0.host]) } ?? connMessage("secondary", l)
        default:
            return connMessage(lib.status, l)
        }
    }

    /// The status line: what is wrong with each library in the worst state, else
    /// the status's own text.
    static func connStatusText(_ payload: StatusPayload?, _ l: L10n, known: [LibraryInfo] = []) -> String {
        guard let payload = payload else { return "" }
        if !connProblems.contains(payload.status) { return connMessage(payload.status, l) }
        var seen = Set<String>()
        let texts = payload.libraries
            .filter { $0.status == payload.status }
            .map { connProblem($0, l, known: known) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return texts.isEmpty ? connMessage(payload.status, l) : texts.joined(separator: "; ")
    }

    /// No answer yet, or one that is tried again on its own (not a wrong password or folder).
    static func isConnecting(_ payload: StatusPayload?) -> Bool {
        payload.map { ["unreachable", "timeout", "noroute"].contains($0.status) } ?? true
    }

    static func isProblem(_ payload: StatusPayload?) -> Bool {
        payload.map { connProblems.contains($0.status) } ?? false
    }

    private static func refName(_ ref: LibraryRef, _ l: L10n) -> String {
        libraryName(LibraryNaming(id: ref.id, name: ref.name, source: nil), l)
    }

    static func scanProgressText(_ p: ScanProgress?, _ l: L10n) -> String {
        var text = l.t("scan.listing")
        if let p = p, p.seen > 0 {
            text = l.t("scan.progress", ["files": l.t("scan.files", ["n": p.seen])])
            if p.failed > 0 { text = l.t("scan.unreadable", ["text": text, "n": p.failed]) }
        }
        if let p = p, let library = p.library, p.libraryCount > 1 {
            return l.t("scan.library_progress", [
                "library": refName(library, l), "index": p.libraryIndex, "count": p.libraryCount, "text": text,
            ])
        }
        return text
    }

    static func scanDoneText(_ d: ScanDone, _ l: L10n) -> String {
        if d.cancelled { return d.cancelReason ?? l.t("scan.cancelled") }
        if let error = d.error { return l.t("scan.failed", ["error": error]) }
        var parts = [l.t("scan.done", [
            "files": l.t("scan.files", ["n": d.total]), "read": d.read, "failed": d.failed, "removed": d.removed,
        ])]
        if d.skippedDirs > 0 { parts.append(l.t("scan.skipped_dirs", ["n": d.skippedDirs])) }
        let names = { (libs: [LibraryRef]) in libs.map { refName($0, l) }.joined(separator: ", ") }
        if !d.offline.isEmpty { parts.append(l.t("scan.offline", ["names": names(d.offline)])) }
        if !d.fromBackup.isEmpty { parts.append(l.t("scan.from_backup", ["names": names(d.fromBackup)])) }
        if !d.looksEmpty.isEmpty { parts.append(l.t("scan.looks_empty", ["names": names(d.looksEmpty)])) }
        return parts.joined(separator: " ")
    }

    /// `ms` as "m:ss", or "h:mm:ss" from an hour on (or always, with `hours`).
    static func formatTime(_ ms: UInt64, hours: Bool = false) -> String {
        let total = ms / 1000
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        func two(_ v: UInt64) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return hours || h > 0 ? "\(h):\(two(m)):\(two(s))" : "\(m):\(two(s))"
    }

    /// "1:23 / 4:56"; just the elapsed time when the length is unknown.
    static func positionText(_ positionMs: UInt64, _ durationMs: UInt64?) -> String {
        guard let duration = durationMs, duration > 0 else { return formatTime(positionMs) }
        let hours = duration >= 3_600_000
        return "\(formatTime(min(positionMs, duration), hours: hours)) / \(formatTime(duration, hours: hours))"
    }
}

/// Lowercase, no diacritics, trimmed: "Škoda" and "skoda" match (ui/lib.mjs foldForSearch).
func foldForSearch(_ text: String) -> String {
    text.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
        .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        .trimmingCharacters(in: .whitespaces)
}

extension Texts {
    /// "<stem> 2026-12-23.m3u8" in local time (ui/lib.mjs exportFileName).
    static func exportFileName(_ stem: String, _ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let day = "\(parts.year ?? 1970)-\(two(parts.month ?? 1))-\(two(parts.day ?? 1))"
        return "\(stem.isEmpty ? "Playlist" : stem) \(day).m3u8"
    }

    /// The track notification: "Artist – Title" and the year (src-tauri media.rs).
    static func notificationText(_ np: NowPlaying) -> (title: String, body: String) {
        let title = [np.artist, np.title].map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " – ")
        return (title, np.year.map(String.init) ?? "")
    }

    /// A banned track's label; its path when it has no tags.
    static func bannedLabel(_ track: BannedTrack) -> String {
        let label = trackLabel(artist: track.artist, title: track.title, year: track.year)
        return label == "—" ? track.relPath : label
    }

    /// The output device list: the system default, every device, and the saved
    /// one when it is not connected (ui/app.js loadDevices). `name` nil: default.
    static func deviceChoices(_ names: [String], saved: String?, _ l: L10n) -> [(title: String, name: String?)] {
        var choices: [(title: String, name: String?)] = [(l.t("settings.device_default"), nil)]
        choices += names.map { ($0, $0) }
        if let saved = saved, !saved.isEmpty, !names.contains(saved) {
            choices.append((l.t("settings.device_missing", ["name": saved]), saved))
        }
        return choices
    }

    /// Where a library is; an SMB library without a server says so (not "smb:///").
    static func libraryLocation(_ library: LibraryInfo, _ l: L10n) -> String {
        if case let .smb(primary, _) = library.source, primary.host.trimmingCharacters(in: .whitespaces).isEmpty {
            return l.t("conn.not_set_up")
        }
        return library.location
    }

    /// Where an entry moved up or down goes; nil at either end.
    static func moveTarget(index: Int, up: Bool, count: Int) -> Int? {
        let to = index + (up ? -1 : 1)
        return to >= 0 && to < count ? to : nil
    }

    /// The About box's lines: version, then build (commit and date) when known.
    static func aboutLines(version: String, commit: String?, date: String?, _ l: L10n) -> [String] {
        var lines = [l.t("about.version", ["version": version])]
        if let commit = commit, let date = date, !commit.isEmpty, !date.isEmpty {
            lines.append(l.t("about.build", ["commit": commit, "date": date]))
        }
        return lines
    }
}
