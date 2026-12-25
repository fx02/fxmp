// Small AppKit helpers: controls made in code (no nibs), layout with stack views.

import AppKit

enum UI {
    static func label(_ text: String = "", size: CGFloat = 0, bold: Bool = false,
                      color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        let points = size > 0 ? size : NSFont.systemFontSize
        field.font = bold ? NSFont.boldSystemFont(ofSize: points) : NSFont.systemFont(ofSize: points)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    /// A label that wraps onto more lines.
    /// With `fillsWidth` (a label pinned to its column's width) it wraps at the
    /// width it gets, so it is only as tall as its lines.
    static func wrapping(_ text: String = "", color: NSColor = .secondaryLabelColor, fillsWidth: Bool = false) -> NSTextField {
        let field = WrappingLabel(wrappingLabelWithString: text)
        field.fillsWidth = fillsWidth
        field.textColor = color
        // Without a width to wrap at, its first layout asks for a very tall label;
        // once laid out it wraps at its own width (WrappingLabel).
        field.preferredMaxLayoutWidth = 560
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func button(_ title: String, _ target: AnyObject?, _ action: Selector, tip: String? = nil) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.toolTip = tip
        // A symbol for a title (▲ ▼) is read out by its tip.
        if let tip = tip, title.count <= 2 { button.setAccessibilityLabel(tip) }
        return button
    }

    /// A play/pause, previous or next button: a symbol `drop` points lower in the
    /// system's rounded bezel, where symbols otherwise sit above its middle.
    static func glyphButton(_ title: String, _ target: AnyObject?, _ action: Selector, tip: String,
                            drop: CGFloat) -> NSButton {
        let button = GlyphButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.toolTip = tip
        // VoiceOver reads the tip, not the symbol's Unicode name.
        button.setAccessibilityLabel(tip)
        button.bezelDrop = drop
        return button
    }

    /// A small button with a template image (the system's own pictures, macOS 10.13).
    static func iconButton(_ imageName: NSImage.Name, _ target: AnyObject?, _ action: Selector, tip: String) -> NSButton {
        let image = NSImage(named: imageName) ?? NSImage()
        let button = IconButton(image: image, target: target, action: action)
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        return button
    }

    static func checkbox(_ title: String, _ target: AnyObject?, _ action: Selector?) -> NSButton {
        NSButton(checkboxWithTitle: title, target: target, action: action)
    }

    static func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    static func column(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    /// Pins `child` to the edges of `parent`, inset by `inset`.
    static func fill(_ parent: NSView, with child: NSView, inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    /// A view-based table in a scroll view, without a header; column `flexible`
    /// takes the width the others leave.
    static func table(columns: [(id: String, width: CGFloat)], flexible: String) -> (NSScrollView, KeyTableView) {
        let table = KeyTableView()
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            tableColumn.width = column.width
            tableColumn.minWidth = min(column.width, 40)
            tableColumn.resizingMask = column.id == flexible ? .autoresizingMask : .userResizingMask
            table.addTableColumn(tableColumn)
        }
        table.headerView = nil
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return (scroll, table)
    }

    /// A reusable text cell for `table`.
    static func cell(_ table: NSTableView, _ id: String, _ text: String,
                     bold: Bool = false, color: NSColor = .labelColor, alignRight: Bool = false) -> NSTableCellView {
        let identifier = NSUserInterfaceItemIdentifier("cell." + id)
        let view: NSTableCellView
        if let reused = table.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
            view = reused
        } else {
            view = NSTableCellView()
            view.identifier = identifier
            let field = label()
            field.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(field)
            view.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
                field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        }
        let field = view.textField!
        field.stringValue = text
        field.font = bold ? NSFont.boldSystemFont(ofSize: NSFont.systemFontSize) : NSFont.systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = color
        field.alignment = alignRight ? .right : .left
        return view
    }

    /// Asks a yes/no question; true for the first button.
    static func confirm(_ title: String, _ text: String, ok: String, cancel: String, window: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: cancel)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// A menu item that runs `action`.
    static func menuItem(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> NSMenuItem {
        let handler = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = handler
        item.representedObject = handler
        item.isEnabled = enabled
        return item
    }

    /// Puts `text` on the clipboard; whether it worked.
    @discardableResult
    static func copy(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }

    /// A two-line cell: `text` and, smaller and grey below it, `detail`.
    static func twoLineCell(_ table: NSTableView, _ id: String, _ text: String, _ detail: String) -> NSTableCellView {
        let identifier = NSUserInterfaceItemIdentifier("cell2." + id)
        let view: NSTableCellView
        if let reused = table.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
            view = reused
        } else {
            view = NSTableCellView()
            view.identifier = identifier
            let top = label()
            let bottom = label(size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
            let stack = column([top, bottom], spacing: 1)
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
            view.textField = top
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
                stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
                stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                top.widthAnchor.constraint(equalTo: stack.widthAnchor),
                bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
        view.textField?.stringValue = text
        ((view.textField?.superview as? NSStackView)?.arrangedSubviews.last as? NSTextField)?.stringValue = detail
        return view
    }

    static func showError(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text
        alert.runModal()
    }
}

/// The target of a menu item made by `UI.menuItem` (kept alive by the item).
final class MenuAction: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func run() { action() }
}

/// A button whose title (a symbol: ⏮ ▶ ⏸ ⏭) is lowered by `bezelDrop` while it
/// has the system's bezel: the bezel centres the text's line, which puts a
/// symbol without descender above the button's middle. Without the bezel (a
/// player look) the symbol is centred already.
/// A wrapping label as tall as its lines at the width it got: with a fixed
/// wrapping width it kept the height of that width (a one-line note took two).
final class WrappingLabel: NSTextField {
    var fillsWidth = false

    override func layout() {
        super.layout()
        guard fillsWidth else { return }
        let width = bounds.width.rounded(.down)
        if width > 0 && abs(preferredMaxLayoutWidth - width) >= 1 {
            preferredMaxLayoutWidth = width
            invalidateIntrinsicContentSize()
        }
    }
}

/// An image button whose frame is its visible box once a player look takes its
/// bezel away: the rounded bezel's alignment insets (3 pt above and below)
/// otherwise stayed, and its drawn background was 6 pt taller than the others.
final class IconButton: NSButton {
    override var isBordered: Bool {
        get { super.isBordered }
        set {
            super.isBordered = newValue
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
        }
    }

    override var alignmentRectInsets: NSEdgeInsets {
        isBordered ? super.alignmentRectInsets : NSEdgeInsetsZero
    }
}

final class GlyphButton: NSButton {
    var bezelDrop: CGFloat = 0 { didSet { reapply() } }

    override var title: String {
        get { super.title }
        set { super.title = newValue; reapply() }
    }

    override var font: NSFont? {
        get { super.font }
        set { super.font = newValue; reapply() }
    }

    override var isBordered: Bool {
        get { super.isBordered }
        set { super.isBordered = newValue; reapply() }
    }

    override var attributedTitle: NSAttributedString {
        get { super.attributedTitle }
        set { super.attributedTitle = adjusted(newValue) }
    }

    private func reapply() {
        super.attributedTitle = adjusted(super.attributedTitle)
    }

    private func adjusted(_ title: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: title)
        let all = NSRange(location: 0, length: result.length)
        result.addAttribute(.baselineOffset, value: isBordered ? -bezelDrop : 0, range: all)
        // One line, centred: the same layout (and so the same place) for every symbol.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        result.addAttribute(.paragraphStyle, value: paragraph, range: all)
        // Once a title has attributes, a new font reaches it only this way.
        if let font = super.font {
            result.addAttribute(.font, value: font, range: all)
            // Font fallback (the symbols come from another font) follows this one.
            result.removeAttribute(NSAttributedString.Key("NSOriginalFont"), range: all)
        }
        return result
    }
}

/// What Return and Delete do in a list.
struct ListKeys {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    /// Whether `event` was one of them (without a modifier key).
    func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        let action: (() -> Void)?
        switch event.keyCode {
        case 36, 76: action = onReturn // Return, Enter
        case 51, 117: action = onDelete // Backspace, Delete
        default: return false
        }
        action?()
        return action != nil
    }
}

final class KeyTableView: NSTableView {
    var keys = ListKeys()
    override func keyDown(with event: NSEvent) {
        if !keys.handle(event) { super.keyDown(with: event) }
    }
}

final class KeyOutlineView: NSOutlineView {
    var keys = ListKeys()
    override func keyDown(with event: NSEvent) {
        if !keys.handle(event) { super.keyDown(with: event) }
    }
}
