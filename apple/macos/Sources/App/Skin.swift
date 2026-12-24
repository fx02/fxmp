// Paints the now-playing bar in the player skin of Settings → Player look, and
// gives every part its system look back for Classic.

import AppKit

enum SkinPaint {
    static func color(_ hex: UInt32, alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: CGFloat(alpha))
    }

    private static let heightId = "fxmp.skin.height"
    private static let widthId = "fxmp.skin.width"

    /// The button's constraint of that identifier, made inactive the first time.
    private static func constraint(_ button: NSButton, _ id: String, _ make: () -> NSLayoutConstraint) -> NSLayoutConstraint {
        if let found = button.constraints.first(where: { $0.identifier == id }) { return found }
        let made = make()
        made.identifier = id
        return made
    }

    /// A bar button in `fill` (nil: the system's rounded button again).
    static func button(_ button: NSButton, _ fill: SkinFill?, radius: CGFloat, round: Bool = false) {
        let height: CGFloat = 28
        let heightConstraint = constraint(button, heightId) { button.heightAnchor.constraint(equalToConstant: height) }
        // Without a bezel the button is as wide as its text: the padding a bezel had.
        let widthConstraint = constraint(button, widthId) { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 36) }
        let title = button.title
        let font = button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        // Image buttons keep their picture; only text buttons get a coloured title.
        let hasText = button.imagePosition != .imageOnly
        guard let fill = fill else {
            heightConstraint.isActive = false
            widthConstraint.isActive = false
            guard !button.isBordered else { return }
            button.isBordered = true
            button.bezelStyle = .rounded
            button.layer?.backgroundColor = nil
            button.layer?.borderWidth = 0
            button.layer?.cornerRadius = 0
            if hasText { button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font]) }
            if #available(macOS 10.14, *) { button.contentTintColor = nil }
            return
        }
        heightConstraint.isActive = true
        let textWidth = hasText ? ceil((title as NSString).size(withAttributes: [.font: font]).width) : 0
        widthConstraint.constant = max(36, textWidth + 24)
        widthConstraint.isActive = true
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = fill.fill.map { color($0, alpha: fill.fillAlpha).cgColor } ?? NSColor.clear.cgColor
        button.layer?.cornerRadius = round ? height / 2 : radius
        button.layer?.borderWidth = fill.border == nil ? 0 : 1
        button.layer?.borderColor = fill.border.map { color($0).cgColor }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        if hasText {
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: font, .foregroundColor: color(fill.text), .paragraphStyle: paragraph,
            ])
        }
        if #available(macOS 10.14, *) { button.contentTintColor = color(fill.text) }
    }

    /// A view's background in `fill` with rounded corners (nil: none).
    static func box(_ view: NSView, _ fill: SkinFill?, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = fill?.fill.map { color($0, alpha: fill!.fillAlpha).cgColor }
        view.layer?.cornerRadius = fill == nil ? 0 : radius
    }

    /// The bar's background (nil: the window's).
    static func background(_ view: NSView, _ skin: SkinColors?) {
        view.wantsLayer = true
        view.layer?.backgroundColor = skin.map { color($0.background).cgColor }
    }

    /// A title shown with the button's current text colour (play/pause changes it).
    static func retitle(_ button: NSButton, _ title: String) {
        guard !button.isBordered, button.attributedTitle.length > 0 else {
            button.title = title
            return
        }
        let attributes = button.attributedTitle.attributes(at: 0, effectiveRange: nil)
        button.attributedTitle = NSAttributedString(string: title, attributes: attributes)
    }
}
