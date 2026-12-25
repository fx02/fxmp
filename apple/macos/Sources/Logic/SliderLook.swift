// The slider styles of Settings → Sliders (ui/style.css "Slider styles"): the
// choice, where it is kept (this device only, as the web UI's localStorage),
// and each style's geometry, so the drawing in the app follows the numbers
// tested here.

import CoreGraphics
import Foundation

enum SliderStyle: String, CaseIterable {
    case classic, thin, thick, split, pill

    /// The choice's text in `ui/locales` ("settings.sliders_thin").
    var labelKey: String { "settings.sliders_\(rawValue)" }

    /// A stored value; anything unknown is the default, Classic.
    init(stored: String?) {
        self = stored.flatMap(SliderStyle.init(rawValue:)) ?? .classic
    }
}

/// Which slider: the position has the accent colour, the volume its own.
enum SliderRole {
    case seek, volume
}

/// The look of this device (`look.json` in the data folder, like the web UI's
/// `fxmp.look` in localStorage): the slider style, the player skin and the
/// visualization.
enum LookStore {
    static let fileName = "look.json"

    static func sliders(in folder: URL) -> SliderStyle {
        SliderStyle(stored: read(folder)["sliders"] as? String)
    }

    static func skin(in folder: URL) -> PlayerSkin {
        PlayerSkin(stored: read(folder)["skin"] as? String)
    }

    /// Keeps the other keys of the file.
    static func setSliders(_ style: SliderStyle, in folder: URL) throws {
        try set(["sliders": style.rawValue], in: folder)
    }

    static func setSkin(_ skin: PlayerSkin, in folder: URL) throws {
        try set(["skin": skin.rawValue], in: folder)
    }

    static func visual(in folder: URL) -> VisualSettings {
        let look = read(folder)
        var visual = VisualSettings()
        if let effect = (look["viz_effect"] as? String).flatMap(VisualEffect.init(rawValue:)) { visual.effect = effect }
        if let changes = look["viz_auto"] as? Bool { visual.changes = changes }
        if let every = look["viz_seconds"] as? Int, VisualSettings.seconds.contains(every) { visual.every = every }
        if let rate = look["viz_fps"] as? Int, VisualSettings.rates.contains(rate) { visual.rate = rate }
        return visual
    }

    static func setVisual(_ visual: VisualSettings, in folder: URL) throws {
        try set(["viz_effect": visual.effect.rawValue, "viz_auto": visual.changes, "viz_seconds": visual.every,
                 "viz_fps": visual.rate], in: folder)
    }

    private static func read(_ folder: URL) -> [String: Any] {
        let url = folder.appendingPathComponent(fileName)
        return ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
            as? [String: Any]) ?? [:]
    }

    private static func set(_ values: [String: Any], in folder: URL) throws {
        let look = read(folder).merging(values) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: look, options: [.sortedKeys])
        try data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
    }
}

/// What a slider's knob looks like.
enum KnobShape: Equatable {
    /// A filled disc with a light rim (Classic).
    case disc
    /// A ring in the slider's colour around the surface colour (Thin).
    case ring(width: CGFloat)
    /// A disc in the slider's colour (Thick and Pill, only while dragged).
    case solid
    /// A short upright bar (Split).
    case bar
}

/// One style's numbers (ui/style.css): track height, knob size and shape,
/// whether the knob shows only while dragged, and the gap around it.
struct SliderMetrics: Equatable {
    let trackHeight: CGFloat
    let knobSize: CGSize
    let knob: KnobShape?
    let knobOnlyWhilePressed: Bool
    /// Split: the empty space on each side of the knob's centre.
    let gap: CGFloat
    /// How far the knob's centre stays from each end (where 0 and 1 are).
    let inset: CGFloat

    static func of(_ style: SliderStyle, _ role: SliderRole) -> SliderMetrics {
        switch (style, role) {
        case (.classic, _):
            return SliderMetrics(trackHeight: 4, knobSize: CGSize(width: 16, height: 16), knob: .disc,
                                 knobOnlyWhilePressed: false, gap: 0, inset: 8)
        case (.thin, _):
            return SliderMetrics(trackHeight: 6, knobSize: CGSize(width: 18, height: 18), knob: .ring(width: 3),
                                 knobOnlyWhilePressed: false, gap: 0, inset: 9)
        case (.thick, _), (.pill, .seek):
            return SliderMetrics(trackHeight: 10, knobSize: CGSize(width: 18, height: 18), knob: .solid,
                                 knobOnlyWhilePressed: true, gap: 0, inset: 9)
        case (.split, _):
            return SliderMetrics(trackHeight: 12, knobSize: CGSize(width: 4, height: 22), knob: .bar,
                                 knobOnlyWhilePressed: false, gap: 5, inset: 2)
        case (.pill, .volume):
            // One big rounded bar: the fill's edge is the value.
            return SliderMetrics(trackHeight: 28, knobSize: .zero, knob: nil,
                                 knobOnlyWhilePressed: false, gap: 0, inset: 0)
        }
    }

    /// The height the slider asks for (the tallest part, and room for a halo).
    var height: CGFloat {
        max(trackHeight, knobSize.height) + (knob == nil ? 0 : 6)
    }
}

/// Where a slider's parts are, for drawing and for the mouse.
struct SliderLayout: Equatable {
    /// The whole track, a capsule.
    let track: CGRect
    /// The filled part ends here (the colour runs from the track's start).
    let fillEnd: CGFloat
    /// Split: the empty track starts here (after the gap); otherwise `fillEnd`.
    let restStart: CGFloat
    /// The knob, or nil while it is hidden.
    let knob: CGRect?

    static func of(_ metrics: SliderMetrics, bounds: CGRect, fraction: Double, pressed: Bool) -> SliderLayout {
        let value = CGFloat(min(1, max(0, fraction.isFinite ? fraction : 0)))
        let track = CGRect(x: bounds.minX, y: bounds.midY - metrics.trackHeight / 2,
                           width: bounds.width, height: metrics.trackHeight)
        let center = bounds.minX + metrics.inset + value * max(0, bounds.width - 2 * metrics.inset)
        var knob: CGRect?
        if metrics.knob != nil && (pressed || !metrics.knobOnlyWhilePressed) {
            var size = metrics.knobSize
            // Split: the bar narrows while dragged (Material 3).
            if metrics.knob == .bar && pressed { size.width = max(2, size.width - 2) }
            knob = CGRect(x: center - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        // At 0 nothing is filled, also under a hidden knob (Thick, ui/style.css --fill 0%).
        let fillEnd = value == 0 ? track.minX : max(track.minX, center - metrics.gap)
        return SliderLayout(track: track, fillEnd: fillEnd,
                            restStart: min(track.maxX, center + metrics.gap), knob: knob)
    }

    /// The value (0...1) at `x` for a slider `width` wide starting at `minX`.
    static func fraction(atX x: CGFloat, _ metrics: SliderMetrics, minX: CGFloat, width: CGFloat) -> Double {
        let travel = width - 2 * metrics.inset
        guard travel > 0 else { return 0 }
        return Double(min(1, max(0, (x - minX - metrics.inset) / travel)))
    }
}
