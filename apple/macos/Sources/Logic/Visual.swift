// The visualization's rules without its drawing: the effects and their order, when
// it changes by itself, when it runs at all, and how large a picture it draws.

import CoreGraphics
import Foundation

/// The effects, in the order "next" goes through them.
enum VisualEffect: String, CaseIterable {
    case nebula, tunnel, kaleidoscope, aurora, orbits, landscape, liquid, galaxy

    /// The name in `ui/locales`.
    var labelKey: String { "viz.effect_\(rawValue)" }

    func moved(by steps: Int) -> VisualEffect {
        let all = VisualEffect.allCases
        let at = all.firstIndex(of: self)! + steps
        return all[((at % all.count) + all.count) % all.count]
    }
}

/// This device's choices (`look.json`).
struct VisualSettings: Equatable {
    static let seconds = [10, 20, 30, 60, 120, 300]
    static let rates = [60, 30]

    var effect = VisualEffect.nebula
    /// Changes the effect by itself …
    var changes = true
    /// … this often.
    var every = 30
    /// Pictures a second, at most.
    var rate = 60
}

/// One picture's worth of sound from the core (`VisualFrame` in
/// crates/core/src/audio/visual.rs: little-endian floats).
struct SoundPicture {
    static let bands = 64
    static let wave = 512

    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var beat: Float = 0
    var level: Float = 0
    var bands = [Float](repeating: 0, count: SoundPicture.bands)
    /// Left, right, left …
    var wave = [Float](repeating: 0, count: SoundPicture.wave * 2)

    init() {}

    init?(_ data: Data) {
        let count = 5 + SoundPicture.bands + SoundPicture.wave * 2
        guard data.count == count * MemoryLayout<Float>.size else { return nil }
        var all = [Float](repeating: 0, count: count)
        _ = all.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        (bass, mid, treble, beat, level) = (all[0], all[1], all[2], all[3], all[4])
        bands = Array(all[5..<5 + SoundPicture.bands])
        wave = Array(all[(5 + SoundPicture.bands)...])
    }
}

/// When the pictures run: only while somebody can see them and there is something
/// to see. After the music stops they fade for a moment, then nothing runs.
struct VisualClock {
    static let fadeSeconds = 1.6
    /// What is left of the light in a pause.
    static let pausedLight: Double = 0.3

    private(set) var light: Double = 0

    /// The light has got where it goes.
    func isSettled(playing: Bool) -> Bool {
        light == (playing ? 1 : VisualClock.pausedLight)
    }

    mutating func step(playing: Bool, seconds: Double) {
        let goal = playing ? 1 : VisualClock.pausedLight
        let change = max(0, seconds) / VisualClock.fadeSeconds
        light = light < goal ? min(goal, light + change * 2) : max(goal, light - change)
    }

    static func runs(visible: Bool, playing: Bool, settled: Bool) -> Bool {
        visible && (playing || !settled)
    }
}

/// How many pixels are drawn; the screen scales the picture up. The effects are
/// soft, so a Retina screen's every pixel is not worth its price.
struct VisualSize {
    static let mostPixels: CGFloat = 1_600_000
    static let mostPixelsLowPower: CGFloat = 800_000
    /// Steps down while the graphics chip does not keep up.
    static let steps: [CGFloat] = [1, 0.8, 0.62, 0.48]

    private(set) var step = 0
    private var slow = 0
    private var fast = 0

    /// The picture's size for a view of `pixels`.
    func picture(for pixels: CGSize, lowPower: Bool) -> CGSize {
        guard pixels.width >= 1, pixels.height >= 1 else { return CGSize(width: 1, height: 1) }
        let most = lowPower ? VisualSize.mostPixelsLowPower : VisualSize.mostPixels
        let bounded = min(1, (most / (pixels.width * pixels.height)).squareRoot())
        let scale = bounded * VisualSize.steps[step]
        return CGSize(width: max(1, (pixels.width * scale).rounded()),
                      height: max(1, (pixels.height * scale).rounded()))
    }

    /// Takes the seconds one picture kept the graphics chip busy; returns whether
    /// the size changed. Slower than half its time for a second and a half: a step
    /// down; much faster for ten: a step up again.
    mutating func took(_ seconds: Double, rate: Int) -> Bool {
        let share = seconds * Double(rate)
        slow = share > 0.5 ? slow + 1 : max(0, slow - 1)
        fast = share < 0.15 ? fast + 1 : 0
        if slow > rate * 3 / 2, step < VisualSize.steps.count - 1 {
            step += 1
        } else if fast > rate * 10, step > 0 {
            step -= 1
        } else {
            return false
        }
        slow = 0
        fast = 0
        return true
    }
}
