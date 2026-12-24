// The now-playing area: the track (its menu copies it or bans it), the
// transport buttons, position and volume, and the connection status with Retry.

import AppKit

final class PlayerView: NSView, NSMenuDelegate {
    private let model: AppModel
    private let titleLabel = UI.label("", size: 18, bold: true)
    private let artistLabel = UI.label("", size: 14)
    private let albumLabel = UI.label("", color: .secondaryLabelColor)
    private let genreLabel = UI.label("", color: .secondaryLabelColor)
    private var playButton: NSButton!
    private let positionSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let timeLabel = UI.label("0:00")
    private let volumeSlider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let statusDot = UI.label("●")
    private let statusLabel = UI.wrapping()
    private var retryButton: NSButton!
    /// While the user drags the position slider (or just let go), events do not move it.
    private var seekingUntil = Date.distantPast
    private var volumeTouchedAt = Date.distantPast

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        model.observe(self, [.nowPlaying]) { [weak self] in self?.showTrack() }
        model.observe(self, [.position]) { [weak self] in self?.showPosition() }
        model.observe(self, [.status, .libraries]) { [weak self] in self?.showStatus() }
        model.observe(self, [.volume]) { [weak self] in self?.showVolume() }
        showTrack()
        showPosition()
        showStatus()
        volumeSlider.floatValue = model.volume
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let previous = UI.button("⏮", self, #selector(previousTrack), tip: t("player.previous"))
        playButton = UI.button("▶", self, #selector(togglePause), tip: t("player.pause_resume"))
        let next = UI.button("⏭", self, #selector(nextTrack), tip: t("player.next"))
        let ban = UI.button(t("player.ban_label"), self, #selector(ban), tip: t("player.ban"))
        for button in [previous, playButton!, next] {
            button.font = NSFont.systemFont(ofSize: 16)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        }

        positionSlider.target = self
        positionSlider.action = #selector(positionMoved)
        positionSlider.isContinuous = true
        positionSlider.toolTip = t("player.seek")
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        volumeSlider.target = self
        volumeSlider.action = #selector(volumeMoved)
        volumeSlider.isContinuous = true
        volumeSlider.toolTip = t("player.volume")
        volumeSlider.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let volumeLabel = UI.label(t("player.volume"), color: .secondaryLabelColor)

        retryButton = UI.button(t("conn.retry"), self, #selector(retry))
        statusDot.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.preferredMaxLayoutWidth = 560

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = UI.row([previous, playButton, next, ban, spacer, volumeLabel, volumeSlider])
        let positionRow = UI.row([positionSlider, timeLabel])
        let statusRow = UI.row([statusDot, statusLabel, retryButton])
        statusRow.alignment = .firstBaseline
        let column = UI.column([titleLabel, artistLabel, albumLabel, genreLabel, controls, positionRow, statusRow])
        column.setCustomSpacing(12, after: genreLabel)
        for view in [controls, positionRow, statusRow, titleLabel, artistLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        column.setHuggingPriority(.required, for: .vertical)
        UI.fill(self, with: column, inset: 16)
        let menu = NSMenu()
        menu.delegate = self
        self.menu = menu
    }

    /// Right-click on the player: copy the song, Never play again (ui/app.js
    /// nowPlayingMenu, without the lookups).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let np = model.nowPlaying else { return }
        for item in model.trackMenuItems(artist: np.artist, title: np.title, year: np.year, id: nil) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(UI.menuItem(model.t("menu.ban")) { [weak self] in self?.model.banCurrent() })
    }

    // MARK: actions

    @objc private func previousTrack() { model.previous() }
    @objc private func nextTrack() { model.next() }
    @objc private func togglePause() { model.togglePause() }
    @objc private func ban() { model.banCurrent() }
    @objc private func retry() { model.retry() }

    @objc private func positionMoved() {
        let duration = currentDuration() ?? 0
        let target = UInt64(positionSlider.doubleValue * Double(duration))
        let type = NSApp.currentEvent?.type
        if type == .leftMouseUp || type == nil || type == .keyDown {
            seekingUntil = Date().addingTimeInterval(1)
            if duration > 0 { model.seek(target) }
        } else {
            seekingUntil = Date().addingTimeInterval(5)
        }
        timeLabel.stringValue = Texts.positionText(target, duration)
    }

    @objc private func volumeMoved() {
        volumeTouchedAt = Date()
        model.setVolume(volumeSlider.floatValue)
    }

    // MARK: showing

    private func currentDuration() -> UInt64? {
        model.position?.durationMs ?? model.nowPlaying?.durationMs
    }

    private func showTrack() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        guard let np = model.nowPlaying else {
            titleLabel.stringValue = t("tray.nothing_playing")
            for label in [artistLabel, albumLabel, genreLabel] {
                label.stringValue = ""
                label.isHidden = true
            }
            playButton.title = "▶"
            positionSlider.isEnabled = false
            return
        }
        titleLabel.stringValue = np.title.isEmpty ? "—" : np.title
        artistLabel.stringValue = np.artist
        albumLabel.stringValue = np.album.isEmpty
            ? (np.year.map(String.init) ?? "")
            : (np.year.map { t("albums.year", ["name": np.album, "year": String($0)]) } ?? np.album)
        genreLabel.stringValue = np.genreDisplay
        for label in [artistLabel, albumLabel, genreLabel] { label.isHidden = label.stringValue.isEmpty }
        playButton.title = np.paused ? "▶" : "⏸"
        playButton.toolTip = np.paused ? t("player.resume") : t("player.pause")
        positionSlider.isEnabled = (np.durationMs ?? 0) > 0
        showPosition()
    }

    private func showPosition() {
        guard Date() >= seekingUntil else { return }
        let positionMs = model.position?.positionMs ?? 0
        let duration = currentDuration()
        if let duration = duration, duration > 0 {
            positionSlider.isEnabled = true
            positionSlider.doubleValue = min(1, Double(positionMs) / Double(duration))
            positionSlider.toolTip = model.t("player.seek")
        } else {
            positionSlider.doubleValue = 0
            positionSlider.toolTip = model.t("player.no_length")
        }
        timeLabel.stringValue = model.nowPlaying == nil ? "" : Texts.positionText(positionMs, duration)
    }

    private func showStatus() {
        let status = model.status
        let problem = Texts.isProblem(status)
        if status == nil {
            statusLabel.stringValue = model.libraries.isEmpty ? ""
                : model.t(model.hasServer ? "conn.checking" : "conn.not_set_up")
        } else {
            statusLabel.stringValue = Texts.connStatusText(status, model.l10n, known: model.libraries)
        }
        statusLabel.textColor = problem ? .systemRed : .secondaryLabelColor
        statusDot.textColor = problem ? .systemRed : (status?.status == "secondary" ? .systemOrange : .systemGreen)
        statusDot.isHidden = status == nil
        statusLabel.toolTip = status?.libraries.map { lib in
            let full = model.libraries.first { $0.id == lib.id }
            let naming = LibraryNaming(id: lib.id, name: lib.name.isEmpty ? (full?.name ?? "") : lib.name, source: full?.source)
            return "\(Texts.libraryName(naming, model.l10n)): \(Texts.connProblem(lib, model.l10n, known: model.libraries))"
        }.joined(separator: "\n")
        retryButton.isHidden = !problem
    }

    private func showVolume() {
        // Not while the user is still moving it (ui/lib.mjs sliderFollows).
        guard Date().timeIntervalSince(volumeTouchedAt) >= 0.5 else { return }
        volumeSlider.floatValue = model.volume
    }
}
