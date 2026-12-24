// The menu bar item's rules, ported from the Tauri tray (src-tauri/src/tray.rs)
// and its click logic (crates/app/src/tray_click.rs).

import Foundation

/// Left clicks on the menu bar item: one click is "Play/Pause", a double click
/// is "Next" and never also pauses. macOS reports single clicks only, so the
/// "Play/Pause" of a first click waits until the double-click window has
/// passed; a second click inside the window cancels it and skips instead.
struct TrayClicks {
    /// The shortest and the longest double-click window, whatever the system says.
    static let minWindow: TimeInterval = 0.25
    static let maxWindow: TimeInterval = 0.4

    enum Action: Equatable {
        /// A double click: "Next" now.
        case double
        /// A first click: ask `due` with this number once the window has passed.
        case wait(UInt64)
    }

    let window: TimeInterval
    private var pending: (seq: UInt64, at: TimeInterval)?
    private var seq: UInt64 = 0

    init(window: TimeInterval) { self.window = window }

    /// The system's double-click interval clamped to `minWindow`...`maxWindow`.
    static func clampWindow(_ system: TimeInterval?) -> TimeInterval {
        guard let system = system, system.isFinite, system > 0 else { return maxWindow }
        return min(max(system, minWindow), maxWindow)
    }

    /// A left button-up on the item at `now` (seconds, any monotonic clock).
    mutating func click(at now: TimeInterval) -> Action {
        if let first = pending, now - first.at <= window {
            pending = nil
            return .double
        }
        seq += 1
        pending = (seq, now)
        return .wait(seq)
    }

    /// Whether the click `seq` still wants its "Play/Pause" at `now`; true at most once.
    mutating func due(_ seq: UInt64, at now: TimeInterval) -> Bool {
        guard let first = pending, first.seq == seq, now - first.at >= window else { return false }
        pending = nil
        return true
    }
}

/// An item of the "Genre" or "Output" submenu.
struct TrayEntry: Equatable {
    let title: String
    /// What it picks: a genre key ("" for All) or a device name ("" for the system default).
    let value: String
    let checked: Bool
}

enum TrayMenu {
    /// Genres in the "Genre" submenu besides "All" and the last selection.
    static let topGenres = 30
    /// Longest track label in the menu, in characters.
    static let labelMaxChars = 60

    /// "All", then the `topGenres` largest known genres by track count, then the
    /// genres of `lastSelection` that are not among them (tag genres only then).
    static func genreEntries(_ genres: [Genre], lastSelection: [String], _ l: L10n) -> [TrayEntry] {
        let byCount = genres.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            let (la, lb) = (a.display.lowercased(), b.display.lowercased())
            if la != lb { return la < lb }
            return a.key < b.key
        }
        func entry(_ g: Genre) -> TrayEntry {
            TrayEntry(title: g.key == unknownGenreKey ? l.t("genres.unknown") : g.display, value: g.key, checked: false)
        }
        let known = byCount.filter { !$0.key.hasPrefix(tagGenrePrefix) }
        let tags = byCount.filter { $0.key.hasPrefix(tagGenrePrefix) }
        var entries = [TrayEntry(title: l.t("genres.all"), value: "", checked: false)]
        entries += known.prefix(topGenres).map(entry)
        entries += (known.dropFirst(topGenres) + tags).filter { lastSelection.contains($0.key) }.map(entry)
        return entries
    }

    /// "System default", every device, a saved device that is not connected
    /// (marked so); the current one checked.
    static func outputEntries(_ devices: [String], current: String?, _ l: L10n) -> [TrayEntry] {
        Texts.deviceChoices(devices, saved: current, l).map { choice in
            TrayEntry(title: choice.title, value: choice.name ?? "", checked: choice.name == current)
        }
    }

    /// "Artist – Title (1991)" for the menu and the tooltip, a long one shortened
    /// before the year; "Nothing playing" without a track.
    static func trackLabel(artist: String?, title: String?, year: Int?, _ l: L10n) -> String {
        let parts = [artist ?? "", title ?? ""].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.isEmpty { return l.t("tray.nothing_playing") }
        let label = parts.joined(separator: " – ")
        let suffix = year.map { " (\($0))" } ?? ""
        let room = labelMaxChars - suffix.count
        if label.count <= room { return label + suffix }
        return String(label.prefix(room - 1)) + "…" + suffix
    }

    /// "fxmp 0.2.0 (abc1234, 2026-12-24)", the menu's last line.
    static func versionText(version: String, commit: String?, date: String?) -> String {
        guard let commit = commit, let date = date, !commit.isEmpty, !date.isEmpty else { return "fxmp \(version)" }
        return "fxmp \(version) (\(commit), \(date))"
    }
}
