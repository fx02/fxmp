// Starts the core in the app's own data folder, then the window, the menu bar
// item and the media controls; saves on quit.

import AppKit

/// Where the app keeps everything: in a release build the Tauri app's own data
/// folder, log folder, keychain service and login item, which this app replaces
/// (resolved by the core's `appIdentity`); a debug build never touches them.
enum Identity {
    static let projectURL = "https://github.com/fx02/fxmp"
    /// Asks a running fxmp (on the same data folder) to show its window.
    static let showNotification = Notification.Name("hr.pvt.fxmp.show")

    private(set) static var paths: AppIdentity!
    /// A debug build on a folder named by FXMP_NATIVE_DATA_DIR.
    private(set) static var throwawayFolder = false

    @discardableResult
    static func resolve() throws -> AppIdentity {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        let folder = environment["FXMP_NATIVE_DATA_DIR"]
        throwawayFolder = !(folder ?? "").isEmpty
        paths = try appIdentity(home: NSHomeDirectory(), debug: true, dataDirOverride: folder,
                                keychainOverride: environment["FXMP_NATIVE_KEYCHAIN_SERVICE"])
        #else
        paths = try appIdentity(home: NSHomeDirectory(), debug: false, dataDirOverride: nil, keychainOverride: nil)
        #endif
        return paths
    }

    static var dataDir: URL { URL(fileURLWithPath: paths.dataDir, isDirectory: true) }

    /// Where the login item goes: the user's LaunchAgents, or in a debug build
    /// a folder inside its own data folder (a test run never changes the real
    /// login items).
    static var launchAgentsFolder: URL { URL(fileURLWithPath: paths.launchAgentsDir, isDirectory: true) }

    /// Whether window sizes and places are remembered (in the app's defaults,
    /// `hr.pvt.fxmp.dev` for a debug build); not on a throwaway data folder.
    static var keepsWindowFrames: Bool { !throwawayFolder }

    /// The running program, as the login item names it.
    static var executable: String? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var mainWindow: MainWindowController?
    private var statusItem: StatusItemController?
    private var mediaControls: MediaControls?
    private let sink = Sink()
    private var termSource: DispatchSourceSignal?
    private var instanceLock: InstanceLock?
    private var keyMonitor: Any?
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOnTerminateSignal()
        do {
            let paths = try Identity.resolve()
            let dataDir = Identity.dataDir
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            guard let lock = takeOver(dataDir: dataDir, realData: paths.realData) else {
                exit(0)
            }
            instanceLock = lock
            let logPath = try initLogging(logDir: paths.logDir)
            NSLog("fxmp: log %@", logPath)
            if importWebLook(webkitDir: paths.webkitDir, dataDir: paths.dataDir) {
                NSLog("fxmp: slider style and player look brought over from the Tauri app")
            }
            let core = try FxmpCore(config: CoreConfig(dataDir: paths.dataDir, keychainService: paths.keychainService),
                                    sink: sink)
            let settings = (try? JSONSerialization.jsonObject(with: Data(try core.settings().utf8))) as? [String: Any] ?? [:]
            let locales = Bundle.main.resourceURL!.appendingPathComponent("locales")
            let model = AppModel(core: core, localesFolder: locales, lookFolder: dataDir,
                                 language: settings["language"] as? String ?? "en",
                                 volume: (settings["volume"] as? NSNumber)?.floatValue ?? 1)
            self.model = model
            sink.model = model
            buildMenu(model)
            watchKeys(model)
            let window = MainWindowController(model: model, mini: settings["mini"] as? Bool ?? false)
            mainWindow = window
            statusItem = StatusItemController(model: model) { [weak self] in self?.mainWindow?.show() }
            mediaControls = MediaControls(model: model)
            model.observe(self, [.language]) { [weak self] in self?.buildMenu(model) }
            model.loadInitial()
            checkConnectionAfterSleep(model)
            refreshLoginItem(enabled: settings["autostart"] as? Bool ?? false)
            // A start at login stays in the menu bar once something is set up.
            let configured = !(settings["libraries"] as? [Any] ?? []).isEmpty ||
                !((settings["primary"] as? [String: Any])?["username"] as? String ?? "").isEmpty
            if !(configured && LoginItem.isAutostartLaunch(CommandLine.arguments)) {
                window.show()
            }
            #if DEBUG
            // For screenshots: FXMP_NATIVE_APPEARANCE=light|dark, and FXMP_NATIVE_SHOW=genres|playlist|
            // playlist-all|artists|artists-open|visual|visual-full|visual-silent|unreadable|settings|settings-end|editor|local|about|
            // player|mini|mini-empty|playing|mini-playing|paused|mini-paused|mic|mini-mic|track-menu|lookup-menu|settings-mic|tray-menu|playlist-genres.
            let environment = ProcessInfo.processInfo.environment
            if #available(macOS 10.14, *), let look = environment["FXMP_NATIVE_APPEARANCE"] {
                NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
            }
            // FXMP_NATIVE_EDGE=1: over the screen's edge but for a strip, so a script can take
            // pictures of the window (screencapture -l) without covering anything.
            if environment["FXMP_NATIVE_EDGE"] != nil, let main = window.window, let screen = NSScreen.main {
                main.level = .floating
                main.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                main.setFrameOrigin(NSPoint(x: screen.frame.maxX - 2, y: screen.frame.minY + 60))
            }
            switch environment["FXMP_NATIVE_SHOW"] {
            case "player"?:
                showPausedTrack(model)
            case "mini"?:
                showPausedTrack(model)
                window.setMini(true)
            case "mini-empty"?: window.setMini(true)
            case "playing"?, "mini-playing"?, "paused"?, "mini-paused"?:
                // A made-up track, playing (the pause glyph) or paused (the play glyph).
                let show = environment["FXMP_NATIVE_SHOW"] ?? ""
                showMadeUpTrack(model, paused: show.hasSuffix("paused"))
                if show.hasPrefix("mini") { window.setMini(true) }
            case "mic"?:
                showPausedTrack(model)
                model.handle(event: "mic-ask", json: "true")
            case "mini-mic"?:
                showPausedTrack(model)
                model.handle(event: "mic-ask", json: "true")
                window.setMini(true)
            case "track-menu"?, "lookup-menu"?:
                showPausedTrack(model)
                let lookUp = environment["FXMP_NATIVE_SHOW"] == "lookup-menu"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { window.popUpTrackMenu(lookUp: lookUp) }
            case "settings-mic"?: window.showSettingsMicrophone()
            case "tray-menu"?:
                showPausedTrack(model)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.statusItem?.openMenu() }
            case "playlist"?: window.selectTab(.playlist)
            case "playlist-genres"?: window.showPlaylistGenres()
            case "artists"?: window.selectTab(.artists)
            case "artists-search"?: window.showArtists(search: environment["FXMP_NATIVE_SEARCH"] ?? "")
            case "artists-open"?: window.showArtistsOpened()
            case "playlist-all"?:
                // Plays every genre (at the saved volume) to show a full playlist.
                model.run({ try $0.playGenres(keys: []) })
                window.selectTab(.playlist)
            case "visual"?, "visual-full"?, "visual-silent"?:
                // FXMP_NATIVE_VISUAL names the effect; it stays.
                if let effect = environment["FXMP_NATIVE_VISUAL"].flatMap(VisualEffect.init(rawValue:)) {
                    model.visual.effect = effect
                    model.visual.changes = false
                }
                let show = environment["FXMP_NATIVE_SHOW"]
                if show != "visual-silent" { model.run({ try $0.playGenres(keys: []) }) }
                window.showVisual(fullScreen: show == "visual-full")
            case "unreadable"?: window.selectTab(.unreadable)
            case "settings"?: window.selectTab(.settings)
            case "settings-end"?: window.selectTab(.settings, scrolledToEnd: true)
            case "editor"?: window.addLibrary()
            case "local"?: window.addLibrary(local: true)
            case "about"?: showAbout()
            default: break
            }
            if let keys = environment["FXMP_NATIVE_KEYS"] { type(keys.components(separatedBy: " "), into: window) }
            #endif
        } catch {
            UI.showError(AppModel.message(error))
            NSApp.terminate(nil)
        }
    }

    /// After the Mac slept the connection to the server is usually dead: it is
    /// checked once the network had a moment to come back.
    private func checkConnectionAfterSleep(_ model: AppModel) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak model] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { model?.systemWoke() }
        }
    }

    /// Space plays or pauses in fxmp's windows, as in other players, unless a text
    /// field, a button or a menu takes it.
    ///
    /// Cmd-Left and Cmd-Right move the cursor while a text is edited; the menu's
    /// Previous and Next would take them first.
    private func watchKeys(_ model: AppModel) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if [123, 124].contains(event.keyCode),
               event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               let text = event.window?.firstResponder as? NSText, text.isEditable {
                text.keyDown(with: event)
                return nil
            }
            guard event.keyCode == 49,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = event.window, window.attachedSheet == nil,
                  window.isKind(of: NSPanel.self) == false else { return event }
            let responder = window.firstResponder
            if responder is NSText || responder is NSButton || responder is NSTextField { return event }
            model.togglePause()
            return nil
        }
    }

    #if DEBUG
    /// FXMP_NATIVE_KEYS="cmd+f abc cmd+left return": sends the keys to the window one
    /// after the other (words are typed) and logs where the cursor and the selection are.
    private func type(_ keys: [String], into controller: MainWindowController) {
        let codes: [String: (UInt16, String)] = [
            "return": (36, "\r"), "delete": (51, "\u{7f}"), "left": (123, "\u{f702}"), "right": (124, "\u{f703}"),
            "down": (125, "\u{f701}"), "tab": (48, "\t"), "space": (49, " "),
        ]
        func send(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags) {
            guard let window = controller.window, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        var left = keys
        Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { timer in
            let responder = controller.window?.firstResponder
            let detail = (responder as? NSTextView).map { "\"\($0.string)\" \($0.selectedRange())" }
                ?? (responder as? NSTableView).map { "rows \(Array($0.selectedRowIndexes))" } ?? ""
            NSLog("fxmp keys: %@ %@, playing %@", responder.map { String(describing: Swift.type(of: $0)) } ?? "-", detail,
                  self.model?.nowPlaying?.title ?? "-")
            guard !left.isEmpty else { return timer.invalidate() }
            let key = left.removeFirst()
            NSLog("fxmp keys: %@", key)
            controller.window?.makeKey()
            let name = key.replacingOccurrences(of: "cmd+", with: "")
            let flags: NSEvent.ModifierFlags = name == key ? [] : .command
            if let (code, text) = codes[name] {
                send(code, text, flags)
            } else if let row = name.hasPrefix("row") ? Int(name.dropFirst(3)) : nil {
                // Focus on the tab's list, with that row selected.
                controller.focusList(row: row)
            } else {
                for letter in name { send(0, String(letter), flags) }
            }
        }
    }

    /// For screenshots, without a sound: the restored (paused) track shown at
    /// 40 % and the volume slider at 65 %, as the views would show those events;
    /// the player itself is not touched (its own position events, which keep
    /// coming while paused, are overruled every quarter second).
    private func showMadeUpTrack(_ model: AppModel, paused: Bool) {
        func track(_ paused: Bool) -> String {
            "{\"id\":1,\"artist\":\"Artist\",\"title\":\"Title\",\"album\":\"Album\",\"year\":2001," +
                "\"genre_display\":\"Rock\",\"paused\":\(paused),\"duration_ms\":200000}"
        }
        var ticks = 0
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            // Toggles a few times first, as clicking play/pause does.
            ticks += 1
            model.handle(event: "now-playing", json: track(ticks < 6 ? ticks % 2 == 0 : paused))
            model.handle(event: "position", json: "{\"id\":1,\"position_ms\":80000,\"duration_ms\":200000}")
            model.handle(event: "audio-changed", json: "{\"volume\":0.65,\"device\":null}")
        }
    }

    private func showPausedTrack(_ model: AppModel) {
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            if let np = model.nowPlaying, let duration = model.position?.durationMs ?? np.durationMs {
                model.handle(event: "position",
                             json: "{\"id\":\(np.id),\"position_ms\":\(duration * 2 / 5),\"duration_ms\":\(duration)}")
            }
            model.handle(event: "audio-changed", json: "{\"volume\":0.65,\"device\":null}")
        }
    }
    #endif

    /// SIGTERM (`kill`, a shutdown script) quits like Cmd+Q, so the playlist and
    /// the settings are saved.
    private func quitOnTerminateSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSource = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Saves the playlist and the settings.
        try? model?.core.shutdown()
    }

    /// Closing the window keeps the app in the menu bar (the Dock icon brings it
    /// back), unless "keep in the tray" is off.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.settings?.closeToTray ?? true)
    }

    /// An existing login item is written again when it starts another copy of the
    /// app (moved since), as the Tauri app does at start.
    /// At start: the login item follows the setting (the Tauri app's item is
    /// taken over as it is when it starts this program).
    private func refreshLoginItem(enabled: Bool) {
        guard let executable = Identity.executable else { return }
        do {
            for change in try LoginItem.refresh(enabled: enabled, executable: executable,
                                                agentsFolder: Identity.launchAgentsFolder) {
                NSLog("fxmp: start at login: %@", change)
            }
        } catch {
            NSLog("fxmp: start at login: %@", error.localizedDescription)
        }
    }

    // MARK: one fxmp

    /// The lock on the data folder, or nil when another fxmp runs: then it is
    /// asked to show its window (not for a start at login) and this one ends.
    /// A release build also hands over to a running copy of the Tauri app,
    /// which has the same bundle id but takes no lock.
    private func takeOver(dataDir: URL, realData: Bool) -> InstanceLock? {
        let quiet = LoginItem.isAutostartLaunch(CommandLine.arguments)
        let me = ProcessInfo.processInfo.processIdentifier
        if realData, let bundleId = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
               .first(where: { $0.processIdentifier != me }) {
            NSLog("fxmp: already running (pid %d)", other.processIdentifier)
            if !quiet { other.activate(options: [.activateIgnoringOtherApps]) }
            return nil
        }
        if let lock = InstanceLock(folder: dataDir) {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(showRequested), name: Identity.showNotification, object: dataDir.path)
            return lock
        }
        NSLog("fxmp: already running on %@", dataDir.path)
        if !quiet {
            DistributedNotificationCenter.default().postNotificationName(
                Identity.showNotification, object: dataDir.path, userInfo: nil, deliverImmediately: true)
            if let pid = InstanceLock.holder(in: dataDir) {
                NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps])
            }
        }
        return nil
    }

    /// Another launch on the same data folder: show the window.
    @objc private func showRequested() {
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.show()
    }

    // MARK: About

    private var usageTimer: Timer?

    @objc private func showAbout() {
        guard let model = model else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let lines = Texts.aboutLines(version: version, commit: info["FxmpCommit"] as? String,
                                     date: info["FxmpBuildDate"] as? String, model.l10n)
        let credits = NSMutableAttributedString()
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: center,
        ]
        // The panel shows the name, the version and the copyright line itself.
        let build = lines.dropFirst().joined(separator: "\n")
        let usage = (try? model.core.usageText()) ?? ""
        credits.append(NSAttributedString(string: "\(build)\n\(usage)\n\n", attributes: plain))
        var link = plain
        link[.link] = URL(string: Identity.projectURL)!
        link[.foregroundColor] = NSColor.linkColor
        credits.append(NSAttributedString(string: model.t("about.github"), attributes: link))
        if let licenses = Bundle.main.url(forResource: "third-party-licenses", withExtension: "txt") {
            credits.append(NSAttributedString(string: "\n", attributes: plain))
            link[.link] = licenses
            credits.append(NSAttributedString(string: model.t("about.licenses"), attributes: link))
        }
        NSApp.orderFrontStandardAboutPanel(options: [
            NSApplication.AboutPanelOptionKey.credits: credits,
            NSApplication.AboutPanelOptionKey.applicationVersion: version,
            // The bundle version is the same as the short one: not shown twice.
            NSApplication.AboutPanelOptionKey(rawValue: "Version"): "",
        ])
        NSApp.activate(ignoringOtherApps: true)
        followUsage(usage, model)
    }

    /// Memory and CPU in the About panel, every second while it is open. The panel is
    /// the system's: without a text view that shows `usage` the first figures stay.
    private func followUsage(_ usage: String, _ model: AppModel) {
        usageTimer?.invalidate()
        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.string.contains(usage) { return text }
            return view.subviews.lazy.compactMap(textView).first
        }
        guard !usage.isEmpty,
              let view = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(textView) }).first else { return }
        var shown = usage
        let timer = Timer(timeInterval: 1, repeats: true) { [weak view] timer in
            guard let view = view, view.window?.isVisible == true, let storage = view.textStorage else {
                return timer.invalidate()
            }
            let range = (storage.string as NSString).range(of: shown)
            guard range.length > 0, let now = try? model.core.usageText() else { return }
            storage.replaceCharacters(in: range, with: now)
            shown = now
        }
        RunLoop.main.add(timer, forMode: .common)
        usageTimer = timer
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindow?.show() }
        return true
    }

    // MARK: menu

    private func buildMenu(_ model: AppModel) {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(item(t("appmenu.about"), #selector(showAbout), ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item(t("tabs.settings") + "…", #selector(showSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: t("appmenu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = appMenu.addItem(withTitle: t("appmenu.hide_others"),
                                     action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: t("appmenu.show_all"),
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: t("tray.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, title: "fxmp", to: main)

        let edit = NSMenu()
        edit.addItem(withTitle: t("appmenu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: t("appmenu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: t("appmenu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: t("appmenu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: t("appmenu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: t("appmenu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(item(t("appmenu.find"), #selector(findInTab), "f"))
        add(edit, title: t("appmenu.edit"), to: main)

        let controls = NSMenu()
        controls.addItem(item(t("player.pause_resume"), #selector(togglePause), "p"))
        controls.addItem(item(t("player.next"), #selector(nextTrack), String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))))
        controls.addItem(item(t("player.previous"), #selector(previousTrack), String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))))
        controls.addItem(item(t("playlist.show_current"), #selector(showCurrentTrack), "l"))
        controls.addItem(.separator())
        controls.addItem(item(t("tray.lookup_current"), #selector(lookUpCurrent), ""))
        controls.addItem(item(t("tray.copy_current"), #selector(copyCurrent), ""))
        controls.addItem(.separator())
        controls.addItem(item(t("tabs.genres"), #selector(showGenres), "1"))
        controls.addItem(item(t("tabs.playlist"), #selector(showPlaylist), "2"))
        controls.addItem(item(t("tabs.artists"), #selector(showArtists), "3"))
        controls.addItem(item(t("tabs.visual"), #selector(showVisual), "4"))
        controls.addItem(item(t("tabs.unreadable"), #selector(showUnreadable), "5"))
        add(controls, title: t("tabs.player"), to: main)

        let window = NSMenu()
        window.addItem(withTitle: t("appmenu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: t("appmenu.zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(withTitle: t("appmenu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(item(t("tray.show"), #selector(showMain), "0"))
        window.addItem(withTitle: t("appmenu.bring_all"),
                       action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        add(window, title: t("appmenu.window"), to: main)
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
    @objc private func findInTab() { mainWindow?.focusSearch() }
    @objc private func showCurrentTrack() { mainWindow?.showCurrentTrack() }
    @objc private func showMain() { mainWindow?.show() }
    @objc private func copyCurrent() { model?.copyCurrentSong() }
    @objc private func lookUpCurrent() { model?.lookUpCurrentSong() }
    @objc private func showGenres() { mainWindow?.selectTab(.genres) }
    @objc private func showPlaylist() { mainWindow?.selectTab(.playlist) }
    @objc private func showArtists() { mainWindow?.selectTab(.artists) }
    @objc private func showVisual() { mainWindow?.selectTab(.visual) }
    @objc private func showUnreadable() { mainWindow?.selectTab(.unreadable) }
    @objc private func showSettings() { mainWindow?.selectTab(.settings) }
}
