// The position and volume sliders, drawn by StyledSliderCell in the style of
// Settings → Sliders (ui/style.css): a rounded track, the part up to the knob
// in the slider's colour (position: the accent, volume: amber), and the
// style's knob, with hover and pressed states in light and dark appearance.

import AppKit

/// The colours of ui/style.css, light and dark.
enum SliderPalette {
    static func isDark(_ view: NSView?) -> Bool {
        if #available(macOS 10.14, *), let view = view {
            return view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        return false
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    /// --accent: the position (and Classic's volume, as the web UI's accent-color).
    static func accent(dark: Bool) -> NSColor { dark ? rgb(0x5cb8a4) : rgb(0x2f7d6d) }

    static func color(_ role: SliderRole, _ style: SliderStyle, dark: Bool) -> NSColor {
        if role == .volume && style != .classic { return dark ? rgb(0xe3a64e) : rgb(0xd08419) }
        return accent(dark: dark)
    }

    /// The empty track: a shade of the window, so it reads on any background.
    static func track(dark: Bool) -> NSColor {
        dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.12)
    }

    /// --surface: the inside of the Thin ring.
    static func surface(dark: Bool) -> NSColor { dark ? rgb(0x2c2c2e) : .white }

    /// Classic's knob.
    static func knob(dark: Bool) -> NSColor { dark ? rgb(0xdcdcdf) : .white }
}

final class StyledSliderCell: NSSliderCell {
    var style: SliderStyle = .classic
    var role: SliderRole = .seek
    /// The player skin's colours (nil: the window's).
    var skin: SkinColors?
    var hovered = false
    var pressed = false

    var metrics: SliderMetrics { SliderMetrics.of(style, role) }

    private func layout(in frame: NSRect) -> SliderLayout {
        let span = maxValue - minValue
        let fraction = span > 0 ? (doubleValue - minValue) / span : 0
        return SliderLayout.of(metrics, bounds: frame, fraction: fraction, pressed: pressed)
    }

    private var drawFrame: NSRect { controlView?.bounds ?? .zero }

    // MARK: drawing

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let dark = skin?.isDark ?? SliderPalette.isDark(controlView)
        let parts = layout(in: cellFrame)
        let color = skin.map { SkinPaint.color(role == .seek ? $0.seek : $0.volume) }
            ?? SliderPalette.color(role, style, dark: dark)
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        let track = controlView.backingAlignedRect(parts.track, options: .alignAllEdgesNearest)
        let radius = track.height / 2
        let capsule = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        // Hover darkens the empty track a little, as the pointer is over it.
        let empty = skin.map { SkinPaint.color($0.track) } ?? SliderPalette.track(dark: dark)
        let emptyColor = hovered && isEnabled ? empty.withAlphaComponent(empty.alphaComponent * 1.45) : empty

        if style == .split {
            NSGraphicsContext.saveGraphicsState()
            capsule.addClip()
            // Each part: the capsule's end outside, a small rounding at the gap.
            let inner: CGFloat = min(2, radius)
            if parts.fillEnd > track.minX + 0.5 {
                let fill = NSRect(x: track.minX - track.height, y: track.minY,
                                  width: parts.fillEnd - track.minX + track.height, height: track.height)
                color.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: fill, xRadius: inner, yRadius: inner).fill()
            }
            if parts.restStart < track.maxX - 0.5 {
                let rest = NSRect(x: parts.restStart, y: track.minY,
                                  width: track.maxX - parts.restStart + track.height, height: track.height)
                emptyColor.withAlphaComponent(emptyColor.alphaComponent * alpha).setFill()
                NSBezierPath(roundedRect: rest, xRadius: inner, yRadius: inner).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        } else {
            emptyColor.withAlphaComponent(emptyColor.alphaComponent * alpha).setFill()
            capsule.fill()
            if parts.fillEnd > track.minX + 0.25 {
                NSGraphicsContext.saveGraphicsState()
                capsule.addClip()
                color.withAlphaComponent(alpha).setFill()
                NSRect(x: track.minX, y: track.minY, width: parts.fillEnd - track.minX, height: track.height).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        if let knob = parts.knob, let shape = metrics.knob {
            drawKnob(controlView.backingAlignedRect(knob, options: .alignAllEdgesNearest),
                     shape: shape, color: color, dark: dark, alpha: alpha)
        }
        if showsFirstResponder && style == .pill && role == .volume {
            // No knob to show the keyboard focus: a thin ring around the bar.
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: track.insetBy(dx: -1.5, dy: -1.5), xRadius: radius + 1.5, yRadius: radius + 1.5)
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    private func drawKnob(_ rect: NSRect, shape: KnobShape, color: NSColor, dark: Bool, alpha: CGFloat) {
        // A soft halo while hovered or dragged (Thin, Classic).
        if isEnabled && (hovered || pressed), shape != .bar {
            let grow: CGFloat = pressed ? 5 : 3.5
            color.withAlphaComponent(pressed ? (dark ? 0.3 : 0.24) : (dark ? 0.2 : 0.14)).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: -grow, dy: -grow)).fill()
        }
        switch shape {
        case .disc:
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: dark ? 0.5 : 0.28)
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.shadowBlurRadius = 1.5
            shadow.set()
            let fill = pressed ? SliderPalette.knob(dark: dark).blended(withFraction: 0.08, of: .black)!
                : SliderPalette.knob(dark: dark)
            fill.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 0, alpha: dark ? 0.25 : 0.12).setStroke()
            let rim = NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25))
            rim.lineWidth = 0.5
            rim.stroke()
        case .ring(let width):
            surface(dark: dark).withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
            color.withAlphaComponent(alpha).setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: width / 2, dy: width / 2))
            ring.lineWidth = width
            ring.stroke()
        case .solid:
            color.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
            surface(dark: dark).withAlphaComponent(0.9 * alpha).setStroke()
            let rim = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            rim.lineWidth = 2
            rim.stroke()
        case .bar:
            color.withAlphaComponent(alpha).setFill()
            let r = rect.width / 2
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        }
    }

    private func surface(dark: Bool) -> NSColor {
        skin.map { SkinPaint.color($0.surface) } ?? SliderPalette.surface(dark: dark)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {}
    override func drawKnob(_ knobRect: NSRect) {}
    override func drawTickMarks() {}

    override func knobRect(flipped: Bool) -> NSRect {
        layout(in: drawFrame).knob ?? .zero
    }

    // MARK: the mouse (the value follows the same geometry as the drawing)

    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        pressed = true
        setValue(at: startPoint)
        controlView.needsDisplay = true
        return true
    }

    override func continueTracking(last lastPoint: NSPoint, current currentPoint: NSPoint, in controlView: NSView) -> Bool {
        setValue(at: currentPoint)
        controlView.needsDisplay = true
        return true
    }

    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint, in controlView: NSView, mouseIsUp flag: Bool) {
        pressed = false
        controlView.needsDisplay = true
    }

    private func setValue(at point: NSPoint) {
        let frame = drawFrame
        let fraction = SliderLayout.fraction(atX: point.x, metrics, minX: frame.minX, width: frame.width)
        doubleValue = minValue + fraction * (maxValue - minValue)
    }
}

/// An NSSlider with a StyledSliderCell: hover, the style, and whether the user
/// is still dragging (`isTracking`; the action comes once more when let go).
final class StyledSlider: NSSlider {
    private(set) var isTracking = false
    private var hoverArea: NSTrackingArea?

    override class var cellClass: AnyClass? {
        get { StyledSliderCell.self }
        set {}
    }

    var styledCell: StyledSliderCell { cell as! StyledSliderCell }

    init(role: SliderRole, style: SliderStyle, value: Double = 0) {
        super.init(frame: .zero)
        cell = StyledSliderCell()
        minValue = 0
        maxValue = 1
        doubleValue = value
        isContinuous = true
        focusRingType = .none
        styledCell.role = role
        styledCell.style = style
        #if DEBUG
        // For screenshots of the states: FXMP_NATIVE_SLIDER_STATE=hover|pressed.
        switch ProcessInfo.processInfo.environment["FXMP_NATIVE_SLIDER_STATE"] {
        case "hover"?: styledCell.hovered = true
        case "pressed"?: styledCell.pressed = true
        default: break
        }
        #endif
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var style: SliderStyle {
        get { styledCell.style }
        set {
            styledCell.style = newValue
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var skin: SkinColors? {
        get { styledCell.skin }
        set {
            styledCell.skin = newValue
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: styledCell.metrics.height)
    }

    override var isFlipped: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        styledCell.hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        styledCell.hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isTracking = true
        super.mouseDown(with: event)
        isTracking = false
        needsDisplay = true
        // Let go: the action once more, now not tracking (a seek happens here).
        sendAction(action, to: target)
    }

    @available(macOS 10.14, *)
    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
    }
}
