// Start at login for the native app: a LaunchAgent in ~/Library/LaunchAgents
// named after the native bundle id, never the Tauri app's (hr.pvt.fxmp). macOS
// reads it at the next login; SMLoginItemSetEnabled would need a helper app and
// SMAppService macOS 13.

import Foundation

enum LoginItem {
    static let label = "hr.pvt.fxmp.native"
    /// Passed at a start at login, so the window stays hidden.
    static let launchArgument = "--autostart"

    static func file(in agentsFolder: URL) -> URL {
        agentsFolder.appendingPathComponent("\(label).plist")
    }

    static func isAutostartLaunch(_ arguments: [String]) -> Bool {
        arguments.contains(launchArgument)
    }

    /// The LaunchAgent that starts `executable` at login.
    static func plist(executable: String) throws -> Data {
        let agent: [String: Any] = [
            "Label": label,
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

    /// Whether an existing LaunchAgent starts another copy of the app (moved
    /// since): then it is written again.
    static func isStale(executable: String, agentsFolder: URL) -> Bool {
        guard let data = try? Data(contentsOf: file(in: agentsFolder)) else { return false }
        return self.executable(of: data) != executable
    }
}
