// Starts the core in the app's own data folder, then the window, the menu bar
// item and the media controls; saves on quit.

import AppKit

/// The native app's data folder and keychain service; never the Tauri app's
/// (`hr.pvt.fxmp`, `fxmp`), which the core refuses anyway.
enum AppIdentity {
    static let dataFolderName = "hr.pvt.fxmp.native"
    static let keychainService = "fxmp-native"

    static func dataDir() -> URL {
        #if DEBUG
        // A debug build can run on a throwaway folder and keychain service.
        if let dir = ProcessInfo.processInfo.environment["FXMP_NATIVE_DATA_DIR"], dir.hasPrefix("/") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(dataFolderName, isDirectory: true)
    }

    static func service() -> String {
        #if DEBUG
        if let service = ProcessInfo.processInfo.environment["FXMP_NATIVE_KEYCHAIN_SERVICE"], !service.isEmpty {
            return service
        }
        #endif
        return keychainService
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var mainWindow: MainWindowController?
    private var statusItem: StatusItemController?
    private var mediaControls: MediaControls?
    private let sink = Sink()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let dataDir = AppIdentity.dataDir()
        do {
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            let logPath = try initLogging(logDir: dataDir.appendingPathComponent("logs").path)
            NSLog("fxmp: log %@", logPath)
            let core = try FxmpCore(config: CoreConfig(dataDir: dataDir.path, keychainService: AppIdentity.service()),
                                    sink: sink)
            let settings = (try? JSONSerialization.jsonObject(with: Data(try core.settings().utf8))) as? [String: Any] ?? [:]
            let locales = Bundle.main.resourceURL!.appendingPathComponent("locales")
            let model = AppModel(core: core, localesFolder: locales,
                                 language: settings["language"] as? String ?? "en",
                                 volume: (settings["volume"] as? NSNumber)?.floatValue ?? 1)
            self.model = model
            sink.model = model
            buildMenu(model)
            let window = MainWindowController(model: model)
            mainWindow = window
            statusItem = StatusItemController(model: model) { [weak self] in self?.mainWindow?.show() }
            mediaControls = MediaControls(model: model)
            model.observe(self, [.language]) { [weak self] in self?.buildMenu(model) }
            model.loadInitial()
            window.show()
            #if DEBUG
            // For screenshots: FXMP_NATIVE_SHOW=genres|playlist|settings|editor.
            switch ProcessInfo.processInfo.environment["FXMP_NATIVE_SHOW"] {
            case "playlist"?: window.selectTab(1)
            case "settings"?: window.selectTab(2)
            case "editor"?: window.addLibrary()
            default: break
            }
            #endif
        } catch {
            UI.showError(AppModel.message(error))
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Saves the playlist and the settings.
        try? model?.core.shutdown()
    }

    /// Closing the window keeps the app in the menu bar; the Dock icon brings it back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindow?.show() }
        return true
    }

    // MARK: menu

    private func buildMenu(_ model: AppModel) {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: t("settings.about") + " fxmp",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item(t("tabs.settings") + "…", #selector(showSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide fxmp", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = appMenu.addItem(withTitle: "Hide Others",
                                     action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: t("tray.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, title: "fxmp", to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit, title: "Edit", to: main)

        let controls = NSMenu(title: t("tabs.player"))
        controls.addItem(item(t("player.pause_resume"), #selector(togglePause), "p"))
        controls.addItem(item(t("player.next"), #selector(nextTrack), String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))))
        controls.addItem(item(t("player.previous"), #selector(previousTrack), String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))))
        controls.addItem(.separator())
        controls.addItem(item(t("tabs.genres"), #selector(showGenres), "1"))
        controls.addItem(item(t("tabs.playlist"), #selector(showPlaylist), "2"))
        add(controls, title: t("tabs.player"), to: main)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(item(t("tray.show"), #selector(showMain), "0"))
        add(window, title: "Window", to: main)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    private func add(_ menu: NSMenu, title: String, to main: NSMenu) {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        holder.submenu = menu
        main.addItem(holder)
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        return menuItem
    }

    @objc private func togglePause() { model?.togglePause() }
    @objc private func nextTrack() { model?.next() }
    @objc private func previousTrack() { model?.previous() }
    @objc private func showMain() { mainWindow?.show() }
    @objc private func showGenres() { mainWindow?.selectTab(0) }
    @objc private func showPlaylist() { mainWindow?.selectTab(1) }
    @objc private func showSettings() { mainWindow?.selectTab(2) }
}
