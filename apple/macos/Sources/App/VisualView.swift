// The Visualization tab: the picture (VisualRenderer), its controls below, and the
// full screen. Nothing runs unless somebody can see it: not in another tab, not
// behind other windows or minimized, and not once a pause has faded it.

import AppKit
import MetalKit

final class VisualView: NSView, MTKViewDelegate {
    private let model: AppModel
    /// The picture and what is written on it; in full screen it moves to `screenWindow`.
    private let stage = VisualStage()
    private let message = UI.wrapping("", color: .white)
    private let songLabel = UI.label("", size: 22, bold: true, color: .white)
    private let bar = NSVisualEffectView()
    private var effectPopup = NSPopUpButton()
    private var autoBox = NSButton()
    private var secondsPopup = NSPopUpButton()
    private var ratePopup = NSPopUpButton()
    private var fullScreenButton = NSButton()

    private var picture: MTKView?
    private var renderer: VisualRenderer?
    private var commands: MTLCommandQueue?
    private var loading = false
    private var clock = VisualClock()
    private var pixels = VisualSize()
    private var lastDraw = CACurrentMediaTime()
    /// Seconds the effect has been shown, for the automatic change.
    private var shownFor = 0.0
    private var listening = false

    private var screenWindow: NSWindow?
    /// The screen it fills.
    private var screenFrame: NSRect?
    private var placement: [NSLayoutConstraint] = []
    private var screenActivity: NSObjectProtocol?
    private var hideControls: DispatchWorkItem?
    private var shownTrack: Int64?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        model.observe(self, [.nowPlaying]) { [weak self] in
            self?.update()
            self?.nameTrack()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if #available(macOS 12.0, *) {
            center.addObserver(self, selector: #selector(powerChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        }
        start()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        if listening { try? model.core.visualStop() }
    }

    // MARK: the graphics

    /// The graphics chip that is on anyway: a visualization is not worth waking a
    /// MacBook Pro's big one.
    private static func device() -> MTLDevice? {
        MTLCopyAllDevices().first { $0.isLowPower && !$0.isHeadless } ?? MTLCreateSystemDefaultDevice()
    }

    private func start() {
        guard let device = VisualView.device(), let commands = device.makeCommandQueue() else {
            say(model.t("viz.no_metal"))
            controls.forEach { $0.isEnabled = false }
            return
        }
        self.commands = commands
        let picture = MTKView(frame: .zero, device: device)
        picture.colorPixelFormat = VisualRenderer.pixelFormat
        picture.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        picture.clearColor = MTLClearColorMake(0, 0, 0, 1)
        picture.autoResizeDrawable = false
        picture.isPaused = true
        picture.enableSetNeedsDisplay = false
        picture.delegate = self
        self.picture = picture
        stage.setPicture(picture)
        update()
    }

    /// Compiled when the tab first shows, off the main thread.
    private func loadRenderer(_ device: MTLDevice) {
        guard renderer == nil, !loading else { return }
        loading = true
        let effect = model.visual.effect
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> VisualRenderer in
                let file = Bundle.main.url(forResource: "visual", withExtension: "metal")!
                let renderer = try VisualRenderer(device: device, source: String(contentsOf: file, encoding: .utf8))
                renderer.show(effect, gently: false)
                return renderer
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case let .success(renderer):
                    self.loading = false
                    self.renderer = renderer
                    self.show(self.model.visual.effect)
                    self.update()
                case let .failure(error):
                    // `loading` stays: it would fail again.
                    NSLog("fxmp: visualization: %@", String(describing: error))
                    self.say(self.model.t("viz.failed", ["error": error.localizedDescription]))
                }
            }
        }
    }

    // MARK: when it runs

    private var playing: Bool { model.nowPlaying.map { !$0.paused } ?? false }

    private var visible: Bool {
        guard let window = stage.window, !stage.isHiddenOrHasHiddenAncestor else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    /// Starts or stops the pictures and the listening, as things are now.
    @objc private func update() {
        guard let picture = picture, let device = picture.device else { return }
        let visible = self.visible
        if visible { loadRenderer(device) }
        guard renderer != nil else { return }
        say(playing || clock.light > 0 ? "" : model.t("viz.nothing"))
        let runs = VisualClock.runs(visible: visible, playing: playing,
                                    settled: clock.isSettled(playing: playing) || clock.light == 0)
        if runs == picture.isPaused {
            if runs {
                fitPicture()
                lastDraw = CACurrentMediaTime()
            }
            picture.isPaused = !runs
        }
        if !runs && listening {
            listening = false
            try? model.core.visualStop()
        }
        // Hidden: the pictures' memory goes too.
        if !visible { renderer?.rest() }
        keepScreenOn()
    }

    @objc private func powerChanged() {
        DispatchQueue.main.async { self.setRate() }
    }

    private var rate: Int {
        if #available(macOS 12.0, *), ProcessInfo.processInfo.isLowPowerModeEnabled { return 30 }
        return model.visual.rate
    }

    private func setRate() {
        picture?.preferredFramesPerSecond = rate
    }

    private func fitPicture() {
        guard let picture = picture, let device = picture.device, !stage.inLiveResize else { return }
        setRate()
        let size = pixels.picture(for: stage.convertToBacking(stage.bounds.size), lowPower: device.isLowPower)
        if picture.drawableSize != size { picture.drawableSize = size }
    }

    override func layout() {
        super.layout()
        if picture?.isPaused == false { fitPicture() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if picture?.isPaused == false { fitPicture() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Another tab, or built again in another language.
        if window == nil && screenWindow == nil { update() }
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let renderer = renderer, let commands = commands else { return }
        let now = CACurrentMediaTime()
        let seconds = min(0.1, max(0.001, now - lastDraw))
        lastDraw = now
        clock.step(playing: playing, seconds: seconds)
        guard let sound = (try? model.core.visualFrame()).flatMap(SoundPicture.init) else { return }
        listening = true
        changeByItself(after: seconds)
        guard let drawable = view.currentDrawable, let buffer = commands.makeCommandBuffer() else { return }
        do {
            try renderer.draw(sound, seconds: Float(seconds), light: Float(clock.light), into: drawable.texture, with: buffer)
        } catch {
            NSLog("fxmp: visualization: %@", String(describing: error))
            view.isPaused = true
            return
        }
        if #available(macOS 10.15, *) {
            buffer.addCompletedHandler { [weak self] buffer in
                let busy = buffer.gpuEndTime - buffer.gpuStartTime
                DispatchQueue.main.async { self?.took(busy) }
            }
        }
        buffer.present(drawable)
        buffer.commit()
        if !playing && clock.isSettled(playing: false) { update() }
    }

    private func took(_ seconds: Double) {
        if pixels.took(seconds, rate: rate) { fitPicture() }
    }

    // MARK: effects

    private func changeByItself(after seconds: Double) {
        shownFor = playing ? shownFor + seconds : shownFor
        if model.visual.changes, shownFor >= Double(model.visual.every) { move(by: 1) }
    }

    private func move(by steps: Int) { show(model.visual.effect.moved(by: steps)) }

    private func show(_ effect: VisualEffect) {
        shownFor = 0
        model.visual.effect = effect
        renderer?.show(effect, gently: picture?.isPaused == false)
        effectPopup.selectItem(at: VisualEffect.allCases.firstIndex(of: effect)!)
    }

    @objc private func previousEffect() { move(by: -1) }
    @objc private func nextEffect() { move(by: 1) }
    @objc private func effectChosen() { show(VisualEffect.allCases[effectPopup.indexOfSelectedItem]) }
    @objc private func autoChanged() {
        model.visual.changes = autoBox.state == .on
        shownFor = 0
    }
    @objc private func secondsChanged() {
        model.visual.every = VisualSettings.seconds[secondsPopup.indexOfSelectedItem]
        shownFor = 0
    }
    @objc private func rateChanged() {
        model.visual.rate = VisualSettings.rates[ratePopup.indexOfSelectedItem]
        setRate()
    }

    // MARK: what it looks like

    private var controls: [NSControl] = []

    private func build() {
        let t = { (key: String) in self.model.t(key) }
        let settings = model.visual
        let previous = UI.button("◀", self, #selector(previousEffect), tip: t("viz.previous_effect"))
        let next = UI.button("▶", self, #selector(nextEffect), tip: t("viz.next_effect"))
        effectPopup = popup(VisualEffect.allCases.map { t($0.labelKey) },
                            at: VisualEffect.allCases.firstIndex(of: settings.effect), #selector(effectChosen))
        autoBox = UI.checkbox(t("viz.auto"), self, #selector(autoChanged))
        autoBox.state = settings.changes ? .on : .off
        secondsPopup = popup(VisualSettings.seconds.map { model.t("viz.seconds", ["n": $0]) },
                             at: VisualSettings.seconds.firstIndex(of: settings.every), #selector(secondsChanged))
        secondsPopup.setAccessibilityLabel(t("viz.auto"))
        ratePopup = popup(VisualSettings.rates.map { model.t("viz.rate", ["n": $0]) },
                          at: VisualSettings.rates.firstIndex(of: settings.rate), #selector(rateChanged))
        ratePopup.toolTip = t("viz.rate_tip")
        fullScreenButton = UI.button(t("viz.fullscreen"), self, #selector(toggleFullScreen))
        controls = [previous, effectPopup, next, autoBox, secondsPopup, ratePopup, fullScreenButton]

        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UI.row([previous, effectPopup, next, autoBox, secondsPopup, gap, ratePopup, fullScreenButton])
        row.setCustomSpacing(16, after: next)
        bar.material = .titlebar
        bar.state = .active
        UI.fill(bar, with: row, inset: 8)

        message.alignment = .center
        songLabel.alignment = .center
        songLabel.isHidden = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black
        shadow.shadowBlurRadius = 6
        for label in [message, songLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.shadow = shadow
            stage.addSubview(label)
        }
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, multiplier: 0.8),
            songLabel.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            songLabel.topAnchor.constraint(equalTo: stage.topAnchor, constant: 40),
            songLabel.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, multiplier: 0.9),
        ])
        stage.toolTip = t("viz.hint")
        stage.setAccessibilityLabel(t("tabs.visual"))
        stage.onDoubleClick = { [weak self] in self?.toggleFullScreen() }
        stage.onMove = { [weak self] in self?.showControls() }
        stage.onKey = { [weak self] key in self?.key(key) ?? false }
        placeAtHome()
    }

    private func popup(_ titles: [String], at index: Int?, _ action: Selector) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: titles)
        popup.selectItem(at: index ?? 0)
        popup.target = self
        popup.action = action
        return popup
    }

    private func say(_ text: String) {
        message.stringValue = text
        message.isHidden = text.isEmpty
    }

    private func placeAtHome() {
        place(in: self) { [
            stage.topAnchor.constraint(equalTo: topAnchor),
            stage.leadingAnchor.constraint(equalTo: leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: stage.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ] }
    }

    /// Moves the picture and the controls into `parent`.
    private func place(in parent: NSView, _ constraints: () -> [NSLayoutConstraint]) {
        NSLayoutConstraint.deactivate(placement)
        for view in [stage, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        placement = constraints()
        NSLayoutConstraint.activate(placement)
    }

    // MARK: full screen

    /// A window of its own over the whole screen: the player and the tabs stay
    /// where they are, and there is no wait for macOS to move to another space.
    @objc func toggleFullScreen() {
        if screenWindow == nil { enterFullScreen() } else { leaveFullScreen() }
    }

    private func enterFullScreen() {
        guard picture != nil, let screen = window?.screen ?? NSScreen.main else { return }
        var frame = screen.frame
        #if DEBUG
        // For screenshots, without covering the screen: FXMP_NATIVE_VISUAL_SCREEN=900x560.
        if let size = ProcessInfo.processInfo.environment["FXMP_NATIVE_VISUAL_SCREEN"]?.split(separator: "x")
            .compactMap({ Double($0) }), size.count == 2 {
            frame = NSRect(x: frame.maxX - 2, y: frame.minY + 160, width: size[0], height: size[1])
        }
        #endif
        let full = VisualScreenWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        full.isReleasedWhenClosed = false
        full.backgroundColor = .black
        full.title = model.t("tabs.visual")
        full.acceptsMouseMovedEvents = true
        full.collectionBehavior = frame == screen.frame ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = NSView()
        full.contentView = content
        screenWindow = full
        screenFrame = screen.frame
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 10
        bar.layer?.masksToBounds = true
        place(in: content) { [
            stage.topAnchor.constraint(equalTo: content.topAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -28),
            bar.widthAnchor.constraint(equalToConstant: 640),
        ] }
        fullScreenButton.title = model.t("viz.leave_fullscreen")
        stage.toolTip = nil
        // The menu bar and the Dock are out of the way while fxmp is in front.
        if window?.styleMask.contains(.fullScreen) != true, frame == screen.frame {
            NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        }
        full.setFrame(frame, display: true)
        if frame != screen.frame { full.level = .floating }
        full.makeKeyAndOrderFront(nil)
        full.makeFirstResponder(stage)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        shownTrack = nil
        nameTrack()
        showControls()
        update()
    }

    /// The screen is gone or has another size. The notification also comes when only
    /// the Dock or the menu bar hides, which entering full screen itself does.
    @objc private func screensChanged() {
        guard let filled = screenFrame, !NSScreen.screens.contains(where: { $0.frame == filled }) else { return }
        leaveFullScreen()
    }

    private func leaveFullScreen() {
        guard let full = screenWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        hideControls?.cancel()
        bar.layer?.cornerRadius = 0
        bar.isHidden = false
        songLabel.isHidden = true
        placeAtHome()
        fullScreenButton.title = model.t("viz.fullscreen")
        stage.toolTip = model.t("viz.hint")
        if NSApp.presentationOptions.contains(.autoHideMenuBar) { NSApp.presentationOptions = [] }
        screenWindow = nil
        full.orderOut(nil)
        window?.makeKeyAndOrderFront(nil)
        update()
    }

    /// The keys while the picture has the keyboard; false: not one of ours.
    private func key(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53 where screenWindow != nil: leaveFullScreen()
        case 123: move(by: -1)
        case 124: move(by: 1)
        default: return false
        }
        return true
    }

    /// Full screen: the mouse moved, so the controls show for a moment.
    private func showControls() {
        guard screenWindow != nil else { return }
        bar.isHidden = false
        hideControls?.cancel()
        let hide = DispatchWorkItem { [weak self] in
            guard let self = self, let full = self.screenWindow else { return }
            // Not from under the mouse.
            if self.bar.frame.contains(full.mouseLocationOutsideOfEventStream) { return self.showControls() }
            self.bar.isHidden = true
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        hideControls = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: hide)
    }

    /// Full screen: a new track's name for a few seconds.
    private func nameTrack() {
        guard screenWindow != nil, let track = model.nowPlaying, track.id != shownTrack else { return }
        shownTrack = track.id
        songLabel.stringValue = Texts.trackLabel(artist: track.artist, title: track.title, year: track.year)
        songLabel.isHidden = false
        songLabel.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self, self.shownTrack == track.id else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 1
                self.songLabel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.shownTrack == track.id { self?.songLabel.isHidden = true }
            })
        }
    }

    /// The screen does not go to sleep on a running full screen.
    private func keepScreenOn() {
        let on = screenWindow != nil && picture?.isPaused == false
        if on && screenActivity == nil {
            screenActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled], reason: "visualization in full screen")
        } else if !on, let activity = screenActivity {
            ProcessInfo.processInfo.endActivity(activity)
            screenActivity = nil
        }
    }
}

/// A borderless window that takes the keyboard.
private final class VisualScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The black area the picture is in: double clicks, keys and the mouse's moves.
private final class VisualStage: NSView {
    var onDoubleClick: (() -> Void)?
    var onMove: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Puts `view` under everything else here.
    func setPicture(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override var acceptsFirstResponder: Bool { true }

    /// The picture and the labels take no clicks of their own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { window?.makeFirstResponder(self) }
    }

    override func mouseMoved(with event: NSEvent) { onMove?() }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}
