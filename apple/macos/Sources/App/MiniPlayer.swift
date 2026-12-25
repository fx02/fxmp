// The mini player (ui/app.js setMini): only the now-playing bar, in a small
// window of its own that the main window gives way to. The track with its
// genre, position and time, previous / play / next / ban, back to the full
// window, and the volume. Its width and place are remembered; the height is
// the bar's.

import AppKit

/// A rounded label in the accent's soft colour (the web UI's genre chip).
final class ChipView: NSView {
    var text = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
            toolTip = text
        }
    }
    /// The player skin's chip (nil: the accent's soft colour).
    var skin: SkinFill? {
        didSet { needsDisplay = true }
    }
    private let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    private let padding = NSSize(width: 8, height: 2)

    private func attributes(dark: Bool) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: skin.map { SkinPaint.color($0.text) } ?? SliderPalette.accent(dark: dark)]
    }

    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: attributes(dark: false))
        return NSSize(width: ceil(size.width) + 2 * padding.width, height: ceil(size.height) + 2 * padding.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let dark = SliderPalette.isDark(self)
        let soft = dark ? NSColor(srgbRed: 0x23 / 255, green: 0x36 / 255, blue: 0x2f / 255, alpha: 1)
            : NSColor(srgbRed: 0xe3 / 255, green: 0xf1 / 255, blue: 0xed / 255, alpha: 1)
        let r = bounds.height / 2
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r - 0.5, yRadius: r - 0.5)
        if let skin = skin {
            if let fill = skin.fill {
                SkinPaint.color(fill, alpha: skin.fillAlpha).setFill()
                shape.fill()
            }
            if let border = skin.border {
                SkinPaint.color(border).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            }
        } else {
            soft.setFill()
            shape.fill()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        var attrs = attributes(dark: dark)
        attrs[.paragraphStyle] = paragraph
        let inner = bounds.insetBy(dx: padding.width, dy: padding.height)
        (text as NSString).draw(with: inner, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    @available(macOS 10.14, *)
    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
    }
}

final class MiniPlayerView: NSView, NSMenuDelegate {
    private let model: AppModel
    private let onExpand: () -> Void
    private let trackLabel = UI.label("—", size: 13, bold: true)
    private let chip = ChipView()
    private var playButton: NSButton!
    private var banButton: NSButton!
    private var barButtons: [NSButton] = []
    private var textRow: NSStackView!
    private let sliders: NowPlayingSliders
    private let micBar: MicBar

    init(model: AppModel, onExpand: @escaping () -> Void) {
        self.model = model
        self.onExpand = onExpand
        sliders = NowPlayingSliders(model: model)
        micBar = MicBar(model: model)
        super.init(frame: .zero)
        build()
        model.observe(self, [.nowPlaying, .settings, .status, .libraries]) { [weak self] in self?.showTrack() }
        model.observe(self, [.look]) { [weak self] in self?.showSkin() }
        showSkin()
        showTrack()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String) -> String { model.t(key) }
        let previous = UI.glyphButton("⏮", self, #selector(previousTrack), tip: t("player.previous"), drop: 0)
        playButton = UI.glyphButton("▶", self, #selector(togglePause), tip: t("player.pause_resume"), drop: 0)
        let next = UI.glyphButton("⏭", self, #selector(nextTrack), tip: t("player.next"), drop: 0)
        banButton = UI.iconButton(NSImage.stopProgressFreestandingTemplateName, self, #selector(ban), tip: t("player.ban"))
        let expand = UI.iconButton(NSImage.enterFullScreenTemplateName, self, #selector(expandWindow), tip: t("player.mini"))
        for button in [previous, playButton!, next, banButton!, expand] {
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
        }
        for button in [previous, playButton!, next] { button.font = NSFont.systemFont(ofSize: 13) }

        trackLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        chip.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(251), for: .horizontal)
        chip.setContentHuggingPriority(.required, for: .horizontal)
        sliders.volume.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sliders.volume.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true

        barButtons = [previous, next, banButton, expand]
        textRow = UI.row([trackLabel, chip])
        let positionRow = UI.row([sliders.position, sliders.time], spacing: 8)
        let controls = UI.row([previous, playButton, next, banButton, expand, sliders.volume], spacing: 4)
        controls.setCustomSpacing(12, after: expand)
        let column = UI.column([textRow, positionRow, micBar, controls])
        for view in [textRow!, positionRow, micBar, controls] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
        chip.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.4).isActive = true
        let menu = NSMenu()
        menu.delegate = self
        self.menu = menu
        trackLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(lookUp)))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.fillNowPlayingMenu(menu)
    }

    @objc private func previousTrack() { model.previous() }
    @objc private func nextTrack() { model.next() }
    @objc private func togglePause() { model.togglePause() }
    @objc private func ban() { model.banCurrent() }
    @objc private func expandWindow() { onExpand() }
    @objc private func lookUp() {
        if model.nowPlaying != nil && !model.lookupOff { model.lookUpCurrentSong() }
    }

    /// Settings → Player look: the bar's colours (Classic: the window's).
    private func showSkin() {
        let skin = model.playerSkin.colors
        SkinPaint.background(self, skin)
        let box = skin?.textBox
        SkinPaint.box(textRow, box, radius: 12)
        textRow.edgeInsets = box == nil ? NSEdgeInsetsZero : NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        trackLabel.textColor = box.map { SkinPaint.color($0.text) } ?? skin.map { SkinPaint.color($0.text) } ?? .labelColor
        chip.skin = skin?.chip
        for button in barButtons {
            SkinPaint.button(button, skin?.button, radius: CGFloat(skin?.buttonRadius ?? 0))
        }
        SkinPaint.button(playButton, skin?.play, radius: CGFloat(skin?.buttonRadius ?? 0), round: skin?.playRound ?? false)
        window?.contentView?.needsLayout = true
    }

    private func showTrack() {
        let np = model.nowPlaying
        let label = np.map { Texts.trackLabel(artist: $0.artist, title: $0.title, year: $0.year) }
            ?? (model.connecting ? model.t("conn.connecting") : "—")
        trackLabel.stringValue = label.isEmpty ? "—" : label
        let hint = model.lookupOff ? "" : model.t("player.lookup_hint", ["service": model.lookupServiceName])
        trackLabel.toolTip = np.map { [label, $0.album, hint].filter { !$0.isEmpty }.joined(separator: " · ") }
        chip.text = np?.genreDisplay ?? ""
        chip.isHidden = chip.text.isEmpty
        SkinPaint.retitle(playButton, np != nil && np?.paused == false ? "⏸" : "▶")
        playButton.toolTip = np?.paused == false ? model.t("player.pause") : model.t("player.resume")
        playButton.setAccessibilityLabel(playButton.toolTip)
        banButton.isEnabled = np != nil
        sliders.position.superview?.isHidden = np == nil
    }
}

final class MiniPlayerController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let onExpand: () -> Void
    private static let autosaveName = "fxmp.mini"

    init(model: AppModel, onExpand: @escaping () -> Void) {
        self.model = model
        self.onExpand = onExpand
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "fxmp"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        model.observe(self, [.language]) { [weak self] in self?.build() }
        // The bar grows when a track starts (its position row shows).
        model.observe(self, [.nowPlaying, .mic, .look]) { [weak self] in
            DispatchQueue.main.async { self?.fitHeight() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        guard let window = window else { return }
        window.contentView = MiniPlayerView(model: model, onExpand: onExpand)
        fitHeight()
    }

    /// The window is exactly as high as the bar; only its width changes.
    private func fitHeight() {
        guard let window = window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = ceil(content.fittingSize.height)
        window.contentMinSize = NSSize(width: 320, height: height)
        window.contentMaxSize = NSSize(width: 4000, height: height)
        let frame = window.frame
        let contentHeight = window.contentRect(forFrameRect: frame).height
        guard abs(contentHeight - height) > 0.5 else { return }
        let newFrame = window.frameRect(forContentRect: NSRect(x: frame.minX, y: frame.minY, width: window.contentRect(forFrameRect: frame).width, height: height))
        // Keep the top edge where it is.
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - newFrame.height, width: frame.width, height: newFrame.height), display: true)
    }

    /// Shows the mini player; the first time where the full window's top left
    /// corner is, as wide as it (the web UI's window keeps its width).
    func show(near main: NSWindow?) {
        guard let window = window else { return }
        if window.frameAutosaveName.isEmpty {
            if Identity.keepsWindowFrames { window.setFrameAutosaveName(MiniPlayerController.autosaveName) }
            if !(Identity.keepsWindowFrames && window.setFrameUsingName(MiniPlayerController.autosaveName)),
               let main = main {
                let frame = window.frame
                window.setFrame(NSRect(x: main.frame.minX, y: main.frame.maxY - frame.height,
                                       width: max(320, min(main.frame.width, 560)), height: frame.height), display: false)
            }
            fitHeight()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func hide() {
        window?.orderOut(nil)
    }

    /// Closing the mini player is closing fxmp's window: it stays in the menu
    /// bar, or quits when "keep in the tray" is off.
    func windowWillClose(_ notification: Notification) {
        if !(model.settings?.closeToTray ?? true) {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
