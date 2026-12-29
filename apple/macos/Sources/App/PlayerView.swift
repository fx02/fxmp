// The now-playing area: the track (a click looks it up, its menu copies it,
// looks it up or bans it), the transport buttons, position and volume, the
// "Microphone in use" question, and the connection status with Retry; in the
// colours of Settings → Player look.

import AppKit

final class PlayerView: NSView, NSMenuDelegate {
    /// How far ⏮ ▶ ⏸ ⏭ (16 pt) are lowered to sit in the middle of the rounded bezel.
    static let glyphDrop: CGFloat = 1
    private let model: AppModel
    private let titleLabel = UI.label("", size: 18, bold: true)
    private let artistLabel = UI.label("", size: 14)
    private let albumLabel = UI.label("", color: .secondaryLabelColor)
    private let genreLabel = UI.label("", color: .secondaryLabelColor)
    private var playButton: NSButton!
    /// Previous, next, ban and the mini player (play/pause has its own colours).
    private var barButtons: [NSButton] = []
    private var textColumn: NSStackView!
    private var volumeLabel: NSTextField!
    private let sliders: NowPlayingSliders
    private let micBar: MicBar
    /// Shrinks the window to the mini player.
    private let onMini: () -> Void
    private let statusDot = UI.label("●")
    private let statusLabel = UI.wrapping()
    private let qualityLabel = UI.wrapping(fillsWidth: true)
    private var retryButton: NSButton!

    init(model: AppModel, onMini: @escaping () -> Void) {
        self.model = model
        self.onMini = onMini
        sliders = NowPlayingSliders(model: model)
        micBar = MicBar(model: model)
        super.init(frame: .zero)
        build()
        model.observe(self, [.nowPlaying, .settings, .status, .libraries]) { [weak self] in self?.showTrack() }
        model.observe(self, [.status, .libraries]) { [weak self] in self?.showStatus() }
        model.observe(self, [.look]) { [weak self] in self?.showSkin() }
        model.observe(self, [.callQuality]) { [weak self] in self?.showCallQuality() }
        showSkin()
        showTrack()
        showStatus()
        showCallQuality()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let previous = UI.glyphButton("⏮", self, #selector(previousTrack), tip: t("player.previous"), drop: PlayerView.glyphDrop)
        playButton = UI.glyphButton("▶", self, #selector(togglePause), tip: t("player.pause_resume"), drop: PlayerView.glyphDrop)
        let next = UI.glyphButton("⏭", self, #selector(nextTrack), tip: t("player.next"), drop: PlayerView.glyphDrop)
        let ban = UI.button(t("player.ban_label"), self, #selector(ban), tip: t("player.ban"))
        for button in [previous, playButton!, next] {
            button.font = NSFont.systemFont(ofSize: 16)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        }

        let mini = UI.iconButton(NSImage.exitFullScreenTemplateName, self, #selector(shrink), tip: t("player.mini"))
        sliders.time.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sliders.volume.widthAnchor.constraint(equalToConstant: 140).isActive = true
        volumeLabel = UI.label(t("player.volume"), color: .secondaryLabelColor)
        barButtons = [previous, next, ban, mini]

        retryButton = UI.button(t("conn.retry"), self, #selector(retry))
        statusDot.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.preferredMaxLayoutWidth = 560

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = UI.row([previous, playButton, next, ban, mini, spacer, volumeLabel, sliders.volume])
        let positionRow = UI.row([sliders.position, sliders.time], spacing: 10)
        let statusRow = UI.row([statusDot, statusLabel, retryButton])
        statusRow.alignment = .firstBaseline
        textColumn = UI.column([titleLabel, artistLabel, albumLabel, genreLabel])
        let column = UI.column([textColumn, controls, positionRow, micBar, statusRow, qualityLabel])
        column.setCustomSpacing(12, after: textColumn)
        for view in [textColumn!, controls, positionRow, micBar, statusRow, qualityLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        column.setHuggingPriority(.required, for: .vertical)
        UI.fill(self, with: column, inset: 16)
        let menu = NSMenu()
        menu.delegate = self
        self.menu = menu
        titleLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(lookUp)))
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
    /// A click on the title looks the song up on the default site (ui/app.js np-label).
    @objc private func lookUp() {
        if model.nowPlaying != nil && !model.lookupOff { model.lookUpCurrentSong() }
    }

    // MARK: showing

    private func showTrack() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        guard let np = model.nowPlaying else {
            titleLabel.stringValue = t(model.connecting ? "conn.connecting" : "tray.nothing_playing")
            for label in [artistLabel, albumLabel, genreLabel] {
                label.stringValue = ""
                label.isHidden = true
            }
            SkinPaint.retitle(playButton, "▶")
            titleLabel.toolTip = nil
            return
        }
        titleLabel.stringValue = np.title.isEmpty ? "—" : np.title
        artistLabel.stringValue = np.artist
        albumLabel.stringValue = np.album.isEmpty
            ? (np.year.map(String.init) ?? "")
            : (np.year.map { t("albums.year", ["name": np.album, "year": String($0)]) } ?? np.album)
        genreLabel.stringValue = np.genreDisplay
        for label in [artistLabel, albumLabel, genreLabel] { label.isHidden = label.stringValue.isEmpty }
        titleLabel.toolTip = model.lookupOff ? nil : t("player.lookup_hint", ["service": model.lookupServiceName])
        SkinPaint.retitle(playButton, np.paused ? "▶" : "⏸")
        playButton.toolTip = np.paused ? t("player.resume") : t("player.pause")
        playButton.setAccessibilityLabel(playButton.toolTip)
    }

    /// Settings → Player look: the bar's colours (Classic: the window's).
    private func showSkin() {
        let skin = model.playerSkin.colors
        SkinPaint.background(self, skin)
        let box = skin?.textBox
        SkinPaint.box(textColumn, box, radius: 14)
        textColumn.edgeInsets = box == nil ? NSEdgeInsetsZero : NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let text = box.map { SkinPaint.color($0.text) } ?? skin.map { SkinPaint.color($0.text) } ?? .labelColor
        let muted = box.map { SkinPaint.color($0.text, alpha: 0.85) } ?? skin.map { SkinPaint.color($0.muted) }
            ?? .secondaryLabelColor
        titleLabel.textColor = text
        artistLabel.textColor = text
        albumLabel.textColor = muted
        genreLabel.textColor = muted
        volumeLabel.textColor = skin.map { SkinPaint.color($0.muted) } ?? .secondaryLabelColor
        for button in barButtons {
            SkinPaint.button(button, skin?.button, radius: CGFloat(skin?.buttonRadius ?? 0))
        }
        SkinPaint.button(playButton, skin?.play, radius: CGFloat(skin?.buttonRadius ?? 0), round: skin?.playRound ?? false)
        showStatus()
    }

    /// "… is in call quality": the output device runs at a call's sample rate.
    private func showCallQuality() {
        let quality = model.callQuality
        qualityLabel.isHidden = quality == nil
        qualityLabel.stringValue = quality.map {
            model.t("audio.call_quality", ["device": $0.device, "khz": $0.khz])
        } ?? ""
        qualityLabel.toolTip = model.t("audio.call_quality_tip")
        qualityLabel.textColor = statusLabel.textColor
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
        let muted = model.playerSkin.colors.map { SkinPaint.color($0.muted) } ?? .secondaryLabelColor
        statusLabel.textColor = problem ? .systemRed : muted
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

/// "Microphone in use" with Lower / Pause / Ignore, while the question is open
/// (the web UI's mic-bar).
final class MicBar: NSStackView {
    private let model: AppModel
    private var title: NSTextField!

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        alignment = .centerY
        title = UI.label(model.t("mic.ask_title"))
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addArrangedSubview(title)
        for answer in ["lower", "pause", "ignore"] {
            let button = UI.button(model.t("mic." + answer), self, #selector(answered(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(answer)
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            addArrangedSubview(button)
        }
        isHidden = !model.micAsking
        model.observe(self, [.mic]) { [weak self] in self?.isHidden = !(self?.model.micAsking ?? false) }
        model.observe(self, [.look]) { [weak self] in self?.showColor() }
        showColor()
    }

    /// The accent of the bar's background: the skin's, else the appearance's.
    private func showColor() {
        let dark = model.playerSkin.colors?.isDark ?? SliderPalette.isDark(self)
        title.textColor = SliderPalette.accent(dark: dark)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        showColor()
    }

    @available(macOS 10.14, *)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showColor()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func answered(_ sender: NSButton) {
        guard let answer = sender.identifier?.rawValue else { return }
        model.micRespond(answer)
    }
}
