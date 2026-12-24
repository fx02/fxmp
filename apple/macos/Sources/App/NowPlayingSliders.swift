// The position slider with its time and the volume slider, shared by the
// player and the mini player: they follow the core's events, seek when the
// user lets go, and take the slider style of Settings → Sliders.

import AppKit

final class NowPlayingSliders {
    private let model: AppModel
    let position: StyledSlider
    let time = UI.label("0:00")
    let volume: StyledSlider
    /// After the user let go of the position slider, events wait a moment.
    private var seekingUntil = Date.distantPast
    private var volumeTouchedAt = Date.distantPast
    private let target = Target()

    init(model: AppModel) {
        self.model = model
        position = StyledSlider(role: .seek, style: model.sliderStyle)
        volume = StyledSlider(role: .volume, style: model.sliderStyle, value: Double(model.volume))
        time.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        time.setContentHuggingPriority(.required, for: .horizontal)
        position.toolTip = model.t("player.seek")
        volume.toolTip = model.t("player.volume")
        target.owner = self
        position.target = target
        position.action = #selector(Target.positionMoved)
        volume.target = target
        volume.action = #selector(Target.volumeMoved)
        model.observe(self, [.position]) { [weak self] in self?.showPosition() }
        model.observe(self, [.nowPlaying]) { [weak self] in self?.showTrack() }
        model.observe(self, [.volume]) { [weak self] in self?.showVolume() }
        model.observe(self, [.look]) { [weak self] in self?.showStyle() }
        showStyle()
        showTrack()
    }

    /// The selector target (an NSObject; this class stays a plain one).
    private final class Target: NSObject {
        weak var owner: NowPlayingSliders?
        @objc func positionMoved() { owner?.positionMoved() }
        @objc func volumeMoved() { owner?.volumeMoved() }
    }

    private func currentDuration() -> UInt64? {
        model.position?.durationMs ?? model.nowPlaying?.durationMs
    }

    private func positionMoved() {
        let duration = currentDuration() ?? 0
        let target = UInt64(position.doubleValue * Double(duration))
        if position.isTracking {
            // Still dragging: only the time shows where it would jump.
            seekingUntil = Date().addingTimeInterval(5)
        } else {
            seekingUntil = Date().addingTimeInterval(1)
            if duration > 0 { model.seek(target) }
        }
        time.stringValue = Texts.positionText(target, duration)
    }

    private func volumeMoved() {
        volumeTouchedAt = Date()
        model.setVolume(volume.floatValue)
    }

    private func showTrack() {
        position.isEnabled = (currentDuration() ?? 0) > 0
        showPosition()
    }

    private func showPosition() {
        guard Date() >= seekingUntil, !position.isTracking else { return }
        let positionMs = model.position?.positionMs ?? 0
        let duration = currentDuration()
        if let duration = duration, duration > 0 {
            position.isEnabled = true
            position.doubleValue = min(1, Double(positionMs) / Double(duration))
            position.toolTip = model.t("player.seek")
        } else {
            position.isEnabled = false
            position.doubleValue = 0
            position.toolTip = model.t("player.no_length")
        }
        time.stringValue = model.nowPlaying == nil ? "" : Texts.positionText(positionMs, duration)
    }

    private func showVolume() {
        // Not while the user is still moving it (ui/lib.mjs sliderFollows).
        guard Date().timeIntervalSince(volumeTouchedAt) >= 0.5, !volume.isTracking else { return }
        volume.floatValue = model.volume
    }

    private func showStyle() {
        position.style = model.sliderStyle
        volume.style = model.sliderStyle
        let skin = model.playerSkin.colors
        position.skin = skin
        volume.skin = skin
        time.textColor = skin.map { SkinPaint.color($0.muted) } ?? .secondaryLabelColor
    }
}
