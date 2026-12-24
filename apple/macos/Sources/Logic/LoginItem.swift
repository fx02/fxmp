// Start at login: the LaunchAgent ~/Library/LaunchAgents/fxmp.plist, the same
// file the Tauri app's autostart plugin writes (its label is the app's name), so
// the native app takes the user's setting over and there is only ever one entry.
// macOS reads it at the next login; SMLoginItemSetEnabled would need a helper
// app and SMAppService macOS 13.

import Foundation

enum LoginItem {
    static let label = "fxmp"
    /// Login items of earlier native builds, removed at start.
    static let formerLabels = ["hr.pvt.fxmp.native"]
    /// Passed at a start at login, so the window stays hidden.
    static let launchArgument = "--autostart"

    static func file(in agentsFolder: URL, label: String = label) -> URL {
        agentsFolder.appendingPathComponent("\(label).plist")
    }

    static func isAutostartLaunch(_ arguments: [String]) -> Bool {
        arguments.contains(launchArgument)
    }

    /// The LaunchAgent that starts `executable` at login (the keys the Tauri
    /// plugin writes, and that the app runs in the user's session).
    static func plist(executable: String) throws -> Data {
        let agent: [String: Any] = [
            "Label": label,
            "AssociatedBundleIdentifiers": [String](),
            "ProgramArguments": [executable, launchArgument],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        return try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
    }

    /// The program a LaunchAgent file starts, if it is one.
    static func executable(of data: Data) -> String? {
        let agent = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return (agent?["ProgramArguments"] as? [String])?.first
    }

    static func exists(agentsFolder: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(in: agentsFolder).path)
    }

    /// Writes (on) or removes (off) the LaunchAgent in `agentsFolder`.
    static func set(_ enabled: Bool, executable: String, agentsFolder: URL) throws {
        let url = file(in: agentsFolder)
        if enabled {
            try FileManager.default.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
            try plist(executable: executable).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Whether an existing LaunchAgent starts another program (the app moved,
    /// or the file is not readable): then it is written again.
    static func isStale(executable: String, agentsFolder: URL) -> Bool {
        guard let data = try? Data(contentsOf: file(in: agentsFolder)) else { return false }
        return self.executable(of: data) != executable
    }

    /// At start, as the Tauri app does: on, the LaunchAgent is written when it
    /// is missing or starts another program; off, an existing one is removed.
    /// Earlier native builds' items go either way. Returns what changed.
    @discardableResult
    static func refresh(enabled: Bool, executable: String, agentsFolder: URL) throws -> [String] {
        var changed: [String] = []
        for former in formerLabels {
            let url = file(in: agentsFolder, label: former)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
                changed.append("removed \(former)")
            }
        }
        let present = exists(agentsFolder: agentsFolder)
        if enabled && (!present || isStale(executable: executable, agentsFolder: agentsFolder)) {
            try set(true, executable: executable, agentsFolder: agentsFolder)
            changed.append("wrote \(label)")
        } else if !enabled && present {
            try set(false, executable: executable, agentsFolder: agentsFolder)
            changed.append("removed \(label)")
        }
        return changed
    }
}
