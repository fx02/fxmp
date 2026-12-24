// The menu bar item (play/pause, next, previous, the current track) and the
// system's media controls: media keys, Control Center and the Touch Bar through
// MPRemoteCommandCenter and MPNowPlayingInfoCenter.

import AppKit
import MediaPlayer

final class StatusItemController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let showWindow: () -> Void
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(model: AppModel, showWindow: @escaping () -> Void) {
        self.model = model
        self.showWindow = showWindow
        super.init()
        item.button?.title = "♫"
        item.button?.font = NSFont.systemFont(ofSize: 15)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        model.observe(self, [.nowPlaying]) { [weak self] in self?.showTooltip() }
        showTooltip()
    }

    private func trackText() -> String {
        guard let np = model.nowPlaying else { return model.t("tray.nothing_playing") }
        return Texts.trackLabel(artist: np.artist, title: np.title, year: np.year)
    }

    private func showTooltip() { item.button?.toolTip = trackText() }

    /// Built when it opens, so it is always current and in the current language.
    func menuNeedsUpdate(_ menu: NSMenu) {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        menu.removeAllItems()
        let track = NSMenuItem(title: trackText(), action: nil, keyEquivalent: "")
        track.isEnabled = false
        menu.addItem(track)
        menu.addItem(.separator())
        let paused = model.nowPlaying?.paused ?? true
        menu.addItem(entry(paused ? t("player.resume") : t("player.pause"), #selector(togglePause)))
        menu.addItem(entry(t("player.next"), #selector(next)))
        menu.addItem(entry(t("player.previous"), #selector(previous)))
        menu.addItem(.separator())
        let lookUp = entry(t("tray.lookup_current"), #selector(lookUpCurrent))
        lookUp.isEnabled = model.nowPlaying != nil && !model.lookupOff
        menu.addItem(lookUp)
        let copy = entry(t("tray.copy_current"), #selector(copyCurrent))
        copy.isEnabled = model.nowPlaying != nil
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(entry(t("tray.show"), #selector(show)))
        menu.addItem(entry(t("tray.quit"), #selector(quit)))
    }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    @objc private func togglePause() { model.togglePause() }
    @objc private func next() { model.next() }
    @objc private func previous() { model.previous() }
    @objc private func show() { showWindow() }
    @objc private func copyCurrent() { model.copyCurrentSong() }
    @objc private func lookUpCurrent() { model.lookUpCurrentSong() }
    @objc private func quit() { NSApp.terminate(nil) }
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
