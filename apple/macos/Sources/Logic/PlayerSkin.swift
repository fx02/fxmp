// The player looks of Settings → Player look (ui/style.css "Player skins"):
// colours on the now-playing bar, kept on this device only like the slider
// style. On a desktop the web UI changes only the bar's colours; so does this.

import Foundation

enum PlayerSkin: String, CaseIterable {
    case classic, light, night, tonal

    /// The choice's text in `ui/locales` ("settings.skin_night").
    var labelKey: String { "settings.skin_\(rawValue)" }

    /// A stored value; anything unknown is the default, Classic.
    init(stored: String?) {
        self = stored.flatMap(PlayerSkin.init(rawValue:)) ?? .classic
    }

    /// The bar's colours; nil for Classic (the window's own).
    var colors: SkinColors? {
        switch self {
        case .classic:
            return nil
        case .light:
            return SkinColors(background: 0xf6f6f4, text: 0x1d1d1f, muted: 0x6e6e73, seek: 0x2f7d6d, volume: 0xd08419,
                              track: 0xe2e2df, surface: 0xffffff,
                              chip: SkinFill(fill: 0xe3f1ed, text: 0x2f7d6d),
                              button: SkinFill(fill: nil, text: 0x1d1d1f), buttonRadius: 6,
                              play: SkinFill(fill: 0x2f7d6d, text: 0xffffff), playRound: true, textBox: nil)
        case .night:
            return SkinColors(background: 0x121214, text: 0xf2f2f4, muted: 0x9a9aa0, seek: 0xff7a59, volume: 0x5cb8a4,
                              track: 0x2a2a2e, surface: 0x121214,
                              chip: SkinFill(fill: nil, text: 0xff7a59, border: 0x3a3a40),
                              button: SkinFill(fill: 0x1c1c1f, text: 0xf2f2f4, border: 0x2c2c30), buttonRadius: 12,
                              play: SkinFill(fill: 0xf2f2f4, text: 0x121214, border: 0xf2f2f4), playRound: false,
                              textBox: nil)
        case .tonal:
            return SkinColors(background: 0xf3f6fb, text: 0x1a1c1e, muted: 0x6e6e73, seek: 0x3b5ba9, volume: 0xc2410c,
                              track: 0xd6dbe5, surface: 0xffffff,
                              chip: SkinFill(fill: 0xffffff, text: 0x1a1c1e, fillAlpha: 0.75),
                              button: SkinFill(fill: 0xdde3ee, text: 0x1a1c1e), buttonRadius: 16,
                              play: SkinFill(fill: 0x3b5ba9, text: 0xffffff), playRound: false,
                              textBox: SkinFill(fill: 0x3b5ba9, text: 0xffffff))
        }
    }
}

/// A filled shape with text: a button, the genre chip, Tonal's text box.
struct SkinFill: Equatable {
    /// nil: no fill (transparent).
    let fill: UInt32?
    let text: UInt32
    var border: UInt32? = nil
    var fillAlpha: Double = 1
}

/// One skin's colours (sRGB hex, as in ui/style.css).
struct SkinColors: Equatable {
    let background: UInt32
    let text: UInt32
    /// The time and the status line.
    let muted: UInt32
    /// --seek-c, --vol-c: the sliders' filled part.
    let seek: UInt32
    let volume: UInt32
    /// --track: the sliders' empty part.
    let track: UInt32
    /// --surface: the inside of the Thin ring.
    let surface: UInt32
    let chip: SkinFill
    /// Previous, next and the other buttons of the bar.
    let button: SkinFill
    let buttonRadius: Double
    /// Play/pause.
    let play: SkinFill
    /// Light's play/pause is a circle.
    let playRound: Bool
    /// Tonal: the track's text sits in a filled box.
    let textBox: SkinFill?

    /// A dark bar (Night): the sliders' knobs and halos for a dark background.
    var isDark: Bool {
        let red = Double((background >> 16) & 0xff), green = Double((background >> 8) & 0xff), blue = Double(background & 0xff)
        return (0.299 * red + 0.587 * green + 0.114 * blue) / 255 < 0.5
    }
}
