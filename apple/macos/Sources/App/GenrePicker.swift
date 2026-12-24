// The playlist's genre filter (ui/app.js #pl-genres): a pop-up button that
// opens a popover with a search field and a checkbox per genre, which stays
// open while genres are ticked.

import AppKit

/// Looks like a pop-up button; a click (or Space) opens `onOpen` instead of a menu.
final class PopoverButton: NSPopUpButton {
    var onOpen: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        onOpen?()
    }

    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        onOpen?()
    }

    /// The one item shows the summary ("All genres", "Rock", "3 genres").
    func show(title: String) {
        removeAllItems()
        addItem(withTitle: title)
    }
}

final class GenrePicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let l10n: () -> L10n
    /// The chosen keys, after every tick.
    private let changed: ([String]) -> Void
    private var genres: [FacetGenre] = []
    private var shown: [FacetGenre] = []
    private(set) var chosen: [String] = []
    private let search = NSSearchField()
    private var allBox: NSButton!
    private var table: NSTableView!
    private var emptyLabel: NSTextField!
    private var listHeight: NSLayoutConstraint!
    private static let rowHeight: CGFloat = 22
    private static let maxListHeight: CGFloat = 264
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = self
        return popover
    }()

    init(l10n: @escaping () -> L10n, changed: @escaping ([String]) -> Void) {
        self.l10n = l10n
        self.changed = changed
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func loadView() {
        let l = l10n()
        search.placeholderString = l.t("genres.filter")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        allBox = UI.checkbox(l.t("playlist.genres_all"), self, #selector(allTicked))
        let (scroll, table) = UI.table(columns: [("genre", 200), ("count", 44)], flexible: "genre")
        self.table = table
        if #available(macOS 11.0, *) { table.style = .plain }
        table.usesAlternatingRowBackgroundColors = false
        table.selectionHighlightStyle = .none
        table.rowHeight = GenrePicker.rowHeight
        table.intercellSpacing = NSSize(width: 4, height: 0)
        table.dataSource = self
        table.delegate = self
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        table.backgroundColor = .clear
        emptyLabel = UI.label(l.t("genres.no_match"), color: .secondaryLabelColor)
        let column = UI.column([search, allBox, scroll, emptyLabel])
        for view in [search, scroll] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        listHeight = scroll.heightAnchor.constraint(equalToConstant: GenrePicker.maxListHeight)
        listHeight.isActive = true
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 288, height: 340))
        UI.fill(root, with: column, inset: 12)
        root.widthAnchor.constraint(equalToConstant: 288).isActive = true
        view = root
        show()
    }

    /// The playlist's genres and the chosen ones; keeps the search.
    func update(_ genres: [FacetGenre], chosen: [String]) {
        self.genres = genres
        self.chosen = chosen
        if isViewLoaded { show() }
    }

    func open(from button: NSView) {
        guard !popover.isShown else {
            popover.performClose(nil)
            return
        }
        _ = view
        search.stringValue = ""
        show()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        view.window?.makeFirstResponder(search)
    }

    private func show() {
        let query = foldForSearch(search.stringValue)
        shown = query.isEmpty ? genres : genres.filter { foldForSearch($0.display).contains(query) }
        allBox.state = chosen.isEmpty ? .on : .off
        // Ticked when nothing is chosen; unticking it alone means nothing.
        allBox.isEnabled = !chosen.isEmpty
        emptyLabel.isHidden = !shown.isEmpty
        table.reloadData()
        // As tall as the genres, up to a scrolling list; the popover follows.
        let rows = CGFloat(max(shown.count, 1))
        listHeight.constant = min(GenrePicker.maxListHeight, rows * (GenrePicker.rowHeight + table.intercellSpacing.height))
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    @objc private func searchChanged() { show() }

    func controlTextDidChange(_ obj: Notification) { show() }

    @objc private func allTicked() {
        chosen = []
        show()
        changed(chosen)
    }

    @objc private func genreTicked(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard row >= 0 && row < shown.count else { return }
        let key = shown[row].key
        if let index = chosen.firstIndex(of: key) {
            chosen.remove(at: index)
        } else {
            chosen.append(key)
        }
        show()
        changed(chosen)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let genre = shown[row]
        if tableColumn?.identifier.rawValue == "count" {
            return UI.cell(tableView, "count", L10n.formatCount(genre.count), color: .secondaryLabelColor, alignRight: true)
        }
        let identifier = NSUserInterfaceItemIdentifier("genre.box")
        let box = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSButton ?? {
            let box = UI.checkbox("", self, #selector(genreTicked(_:)))
            box.identifier = identifier
            box.lineBreakMode = .byTruncatingTail
            return box
        }()
        box.title = genre.display
        box.state = chosen.contains(genre.key) ? .on : .off
        return box
    }
}
