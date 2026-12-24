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
    private let sliders: NowPlayingSliders
    /// Shrinks the window to the mini player.
    private let onMini: () -> Void
    private let statusDot = UI.label("●")
    private let statusLabel = UI.wrapping()
    private var retryButton: NSButton!

    init(model: AppModel, onMini: @escaping () -> Void) {
        self.model = model
        self.onMini = onMini
        sliders = NowPlayingSliders(model: model)
        super.init(frame: .zero)
        build()
        model.observe(self, [.nowPlaying]) { [weak self] in self?.showTrack() }
        model.observe(self, [.status, .libraries]) { [weak self] in self?.showStatus() }
        showTrack()
        showStatus()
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

        let mini = UI.iconButton(NSImage.exitFullScreenTemplateName, self, #selector(shrink), tip: t("player.mini"))
        sliders.time.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sliders.volume.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let volumeLabel = UI.label(t("player.volume"), color: .secondaryLabelColor)

        retryButton = UI.button(t("conn.retry"), self, #selector(retry))
        statusDot.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.preferredMaxLayoutWidth = 560

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = UI.row([previous, playButton, next, ban, mini, spacer, volumeLabel, sliders.volume])
        let positionRow = UI.row([sliders.position, sliders.time], spacing: 10)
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

    /// Right-click on the player: copy the song, Never play again.
    func menuNeedsUpdate(_ menu: NSMenu) {
        model.fillNowPlayingMenu(menu)
    }

    // MARK: actions

    @objc private func previousTrack() { model.previous() }
    @objc private func nextTrack() { model.next() }
    @objc private func togglePause() { model.togglePause() }
    @objc private func ban() { model.banCurrent() }
    @objc private func retry() { model.retry() }
    @objc private func shrink() { onMini() }

    // MARK: showing

    private func showTrack() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        guard let np = model.nowPlaying else {
            titleLabel.stringValue = t("tray.nothing_playing")
            for label in [artistLabel, albumLabel, genreLabel] {
                label.stringValue = ""
                label.isHidden = true
            }
            playButton.title = "▶"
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
}
