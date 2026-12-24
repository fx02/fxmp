// The menu bar item and the system's media controls: media keys, Control
// Center and the Touch Bar through MPRemoteCommandCenter and
// MPNowPlayingInfoCenter.

import AppKit
import MediaPlayer

/// The menu bar item, as the Tauri tray: a click pauses or resumes, a double
/// click skips to the next track, a right click (or a Control-click) opens
/// the menu: the track, Pause, Previous, Next, Ban track, Look up and Copy
/// current song, Genre, Volume (a slider in the menu itself), Output, Show
/// window, Quit and the version.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let showWindow: () -> Void
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var clicks = TrayClicks(window: TrayClicks.clampWindow(NSEvent.doubleClickInterval))
    /// Read in the background: the genre list and the output devices.
    private var genres: [Genre] = []
    private var devices: [String] = []
    private var menuOpen = false
    /// The volume slider: one item for the app's life, so a rebuild keeps it.
    private lazy var volumeView = VolumeMenuView(model: model)
    private lazy var volumeItem: NSMenuItem = {
        let menuItem = NSMenuItem(title: model.t("tray.volume"), action: nil, keyEquivalent: "")
        menuItem.view = volumeView
        return menuItem
    }()

    init(model: AppModel, showWindow: @escaping () -> Void) {
        self.model = model
        self.showWindow = showWindow
        super.init()
        if let button = item.button {
            if let icon = NSImage(named: "tray-next") {
                icon.isTemplate = true
                icon.size = NSSize(width: 16, height: 16)
                button.image = icon
            } else {
                button.title = "♫"
                button.font = NSFont.systemFont(ofSize: 15)
            }
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseDown])
            button.setAccessibilityLabel("fxmp")
        }
        menu.delegate = self
        menu.autoenablesItems = false
        model.observe(self, [.nowPlaying]) { [weak self] in self?.showTooltip() }
        model.observe(self, [.genres]) { [weak self] in self?.loadGenres() }
        model.observe(self, [.settings, .language]) { [weak self] in self?.refreshOpenMenu() }
        showTooltip()
        loadGenres()
        loadDevices()
    }

    private func trackText() -> String {
        let np = model.nowPlaying
        return TrayMenu.trackLabel(artist: np?.artist, title: np?.title, year: np?.year, model.l10n)
    }

    private func showTooltip() {
        item.button?.toolTip = model.nowPlaying == nil ? "fxmp" : trackText()
        refreshOpenMenu()
    }

    private func loadGenres() {
        model.run({ try $0.genres() }, done: { json in
            self.genres = (try? JSON.decode([Genre].self, json)) ?? []
            self.refreshOpenMenu()
        }, failed: { text in NSLog("fxmp: menu bar genres: %@", text) })
    }

    private func loadDevices() {
        model.run({ try $0.devices() }, done: { json in
            self.devices = (try? JSON.decode([String].self, json)) ?? []
            self.refreshOpenMenu()
        }, failed: { text in NSLog("fxmp: menu bar devices: %@", text) })
    }

    // MARK: clicks

    @objc private func buttonClicked() {
        guard let event = NSApp.currentEvent else { return }
        let secondary = event.type == .rightMouseDown || event.type == .rightMouseUp ||
            event.modifierFlags.contains(.control)
        if secondary {
            openMenu()
            return
        }
        switch clicks.click(at: ProcessInfo.processInfo.systemUptime) {
        case .double:
            model.next()
        case let .wait(seq):
            DispatchQueue.main.asyncAfter(deadline: .now() + clicks.window) { [weak self] in
                guard let self = self, self.clicks.due(seq, at: ProcessInfo.processInfo.systemUptime) else { return }
                self.model.togglePause()
            }
        }
    }

    func openMenu() {
        // The device list is read again for the next time (as the Tauri tray does).
        loadDevices()
        #if DEBUG
        // Screenshots in either look (a menu bar menu otherwise follows the menu bar).
        if let look = ProcessInfo.processInfo.environment["FXMP_NATIVE_APPEARANCE"], #available(macOS 10.14, *) {
            menu.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        #endif
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    /// Built when it opens, so it is always current and in the current language.
    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    /// What arrives while the menu is open (devices, genres, a new track) shows at once.
    /// Never while the volume is being dragged: the slider would go away under the mouse.
    private func refreshOpenMenu() {
        if menuOpen && !volumeView.isDragging { fill(menu) }
    }

    private func fill(_ menu: NSMenu) {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let playing = model.nowPlaying != nil
        menu.removeAllItems()
        let track = NSMenuItem(title: trackText(), action: nil, keyEquivalent: "")
        track.isEnabled = false
        menu.addItem(track)
        menu.addItem(.separator())
        let paused = model.nowPlaying?.paused ?? false
        menu.addItem(entry(paused ? t("player.resume") : t("player.pause"), #selector(togglePause), enabled: playing))
        menu.addItem(entry(t("player.previous"), #selector(previous), enabled: playing))
        menu.addItem(entry(t("player.next"), #selector(next)))
        menu.addItem(entry(t("player.ban"), #selector(ban), enabled: playing))
        menu.addItem(.separator())
        menu.addItem(entry(t("tray.lookup_current"), #selector(lookUpCurrent), enabled: playing && !model.lookupOff))
        menu.addItem(entry(t("tray.copy_current"), #selector(copyCurrent), enabled: playing))
        menu.addItem(.separator())
        let lastSelection = model.settings?.lastSelection ?? []
        menu.addItem(submenu(t("tray.genre"), TrayMenu.genreEntries(genres, lastSelection: lastSelection, model.l10n),
                             #selector(genrePicked(_:))))
        volumeView.refresh()
        menu.addItem(volumeItem)
        menu.addItem(submenu(t("tray.output"), TrayMenu.outputEntries(devices, current: model.settings?.device, model.l10n),
                             #selector(outputPicked(_:))))
        menu.addItem(.separator())
        menu.addItem(entry(t("tray.show"), #selector(show)))
        menu.addItem(entry(t("tray.quit"), #selector(quit)))
        menu.addItem(.separator())
        let info = Bundle.main.infoDictionary ?? [:]
        let version = NSMenuItem(title: TrayMenu.versionText(version: info["CFBundleShortVersionString"] as? String ?? "",
                                                            commit: info["FxmpCommit"] as? String,
                                                            date: info["FxmpBuildDate"] as? String),
                                 action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
    }

    private func entry(_ title: String, _ action: Selector, enabled: Bool = true) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        menuItem.isEnabled = enabled
        return menuItem
    }

    private func submenu(_ title: String, _ entries: [TrayEntry], _ action: Selector) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        for e in entries {
            let menuItem = entry(e.title, action)
            menuItem.representedObject = e.value
            menuItem.state = e.checked ? .on : .off
            sub.addItem(menuItem)
        }
        holder.submenu = sub
        holder.isEnabled = !entries.isEmpty
        return holder
    }

    @objc private func togglePause() { model.togglePause() }
    @objc private func next() { model.next() }
    @objc private func previous() { model.previous() }
    /// As the Tauri tray: the track is banned at once, without a question.
    @objc private func ban() { model.banCurrentNow() }
    @objc private func show() { showWindow() }
    @objc private func copyCurrent() { model.copyCurrentSong() }
    @objc private func lookUpCurrent() { model.lookUpCurrentSong() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func genrePicked(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        model.playGenres(key.isEmpty ? [] : [key])
    }

    @objc private func outputPicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        model.changeSetting { try $0.setDevice(name: name.isEmpty ? nil : name) }
    }
}

/// The menu bar menu's Volume: "Volume" and the percentage over a slider in
/// the app's slider style; the volume changes while it is dragged and the
/// menu stays open.
final class VolumeMenuView: NSView {
    private let model: AppModel
    private let title = UI.label("")
    private let percent = UI.label("")
    private let slider: StyledSlider
    private var touchedAt = Date.distantPast
    static let width: CGFloat = 240
    /// The menu's own text inset, so the label lines up with the items.
    static let inset: CGFloat = 14

    var isDragging: Bool { slider.isTracking }

    init(model: AppModel) {
        self.model = model
        slider = StyledSlider(role: .volume, style: model.sliderStyle, value: Double(model.volume))
        super.init(frame: NSRect(x: 0, y: 0, width: VolumeMenuView.width, height: 50))
        title.font = NSFont.menuFont(ofSize: 0)
        percent.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right
        slider.target = self
        slider.action = #selector(moved)
        for view in [title, percent, slider] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset = VolumeMenuView.inset
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            percent.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            percent.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            percent.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            slider.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            bottomAnchor.constraint(equalTo: slider.bottomAnchor, constant: 6),
        ])
        slider.setAccessibilityLabel(model.t("tray.volume"))
        model.observe(self, [.volume]) { [weak self] in self?.showVolume() }
        model.observe(self, [.look]) { [weak self] in self?.slider.style = model.sliderStyle }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The texts in the current language and the current volume.
    func refresh() {
        title.stringValue = model.t("tray.volume")
        slider.setAccessibilityLabel(title.stringValue)
        showVolume()
        let height = fittingSize.height
        setFrameSize(NSSize(width: VolumeMenuView.width, height: height))
    }

    private func showVolume() {
        // Not while the user is moving it, nor just after (the core's echo lags).
        if !slider.isTracking && Date().timeIntervalSince(touchedAt) >= 0.5 {
            slider.floatValue = model.volume
        }
        showPercent(slider.floatValue)
    }

    private func showPercent(_ value: Float) {
        percent.stringValue = model.t("tray.volume_step", ["n": Int((value * 100).rounded())])
    }

    @objc private func moved() {
        touchedAt = Date()
        showPercent(slider.floatValue)
        model.setVolume(slider.floatValue)
    }
}

final class MediaControls {
    private let model: AppModel
    /// When the elapsed time was last handed to the system (it runs the clock on).
    private var reportedAt = Date.distantPast

    init(model: AppModel) {
        self.model = model
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.model.togglePause(); return .success }
        center.playCommand.addTarget { [weak self] _ in
            if self?.model.nowPlaying?.paused ?? true { self?.model.togglePause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            if self?.model.nowPlaying?.paused == false { self?.model.togglePause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.model.next(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.model.previous(); return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.model.seek(UInt64(max(0, event.positionTime) * 1000))
            return .success
        }
        model.observe(self, [.nowPlaying]) { [weak self] in self?.update(force: true) }
        model.observe(self, [.position]) { [weak self] in self?.update(force: false) }
        update(force: true)
    }

    private func update(force: Bool) {
        let info = MPNowPlayingInfoCenter.default()
        guard let np = model.nowPlaying else {
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        // The position comes several times a second; the system runs the clock itself.
        guard force || Date().timeIntervalSince(reportedAt) > 10 else { return }
        reportedAt = Date()
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: np.title,
            MPMediaItemPropertyArtist: np.artist,
            MPMediaItemPropertyAlbumTitle: np.album,
            MPMediaItemPropertyGenre: np.genreDisplay,
            MPNowPlayingInfoPropertyPlaybackRate: np.paused ? 0.0 : 1.0,
        ]
        let position = model.position?.id == np.id ? model.position : nil
        if let duration = position?.durationMs ?? np.durationMs {
            values[MPMediaItemPropertyPlaybackDuration] = Double(duration) / 1000
        }
        values[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(position?.positionMs ?? 0) / 1000
        info.nowPlayingInfo = values
        info.playbackState = np.paused ? .paused : .playing
    }
}
