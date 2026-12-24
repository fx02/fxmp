// The genres: a filterable list in sections (known genres, then the names from
// the tags and Unknown under "Unsupported genres"), several can be selected and
// played or added to the playlist, or all played; a genre's menu adds it or
// merges it into a known genre; the library scan (refresh, cancel, progress).

import AppKit

final class GenresView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let model: AppModel
    private var genres: [Genre] = []
    private var shown: [Genre] = []
    /// What the table shows: `shown` with the section heading.
    private var rows: [GenreRow] = []
    private let filterField = NSSearchField()
    private var table: NSTableView!
    private var playButton: NSButton!
    private var addButton: NSButton!
    private var allButton: NSButton!
    private var scanButton: NSButton!
    private let scanLabel = UI.wrapping()
    private let emptyLabel = UI.wrapping(fillsWidth: true)

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        model.observe(self, [.genres]) { [weak self] in self?.reload() }
        model.observe(self, [.scan]) { [weak self] in self?.showScan() }
        model.observe(self, [.libraries]) { [weak self] in self?.showEmpty() }
        reload()
        showScan()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        filterField.placeholderString = t("genres.filter")
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.sendsSearchStringImmediately = true
        playButton = UI.button(t("genres.play_selected"), self, #selector(playSelected))
        addButton = UI.button(t("genres.add_selected"), self, #selector(addSelected), tip: t("genres.add_selected_title"))
        allButton = UI.button(t("genres.all"), self, #selector(playAll))
        scanButton = UI.button(t("settings.refresh"), self, #selector(scanPressed))

        let (scroll, table) = UI.table(columns: [("name", 360), ("count", 80)], flexible: "name")
        self.table = table
        table.allowsMultipleSelection = true
        table.floatsGroupRows = false
        // The full-width style of macOS 11 and later puts a gap above every group row.
        if #available(macOS 11.0, *) { table.style = .plain }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.keys.onReturn = { [weak self] in self?.playSelected() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let top = UI.row([filterField, playButton, addButton, allButton])
        filterField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bottom = UI.row([scanButton, scanLabel])
        bottom.alignment = .firstBaseline
        let column = UI.column([top, scroll, emptyLabel, bottom])
        for view in [top, scroll, bottom, emptyLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
    }

    private func reload() {
        model.run({ try $0.genres() }, done: { json in
            let selected = Set(self.selectedKeys())
            self.genres = Texts.genreView((try? JSON.decode([Genre].self, json)) ?? [], self.model.l10n)
            self.applyFilter(keeping: selected)
        })
    }

    private func applyFilter(keeping selected: Set<String>) {
        let query = foldForSearch(filterField.stringValue)
        shown = query.isEmpty ? genres : genres.filter { foldForSearch($0.display).contains(query) }
        rows = Texts.genreRows(shown, model.l10n)
        table.reloadData()
        let keep = IndexSet(rows.indices.filter { rows[$0].genre.map { selected.contains($0.key) } ?? false })
        table.selectRowIndexes(keep, byExtendingSelection: false)
        allButton.isEnabled = !genres.isEmpty
        updatePlayButton()
        showEmpty()
    }

    private func selectedKeys() -> [String] {
        table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].genre?.key : nil }
    }

    private func updatePlayButton() {
        let n = selectedKeys().count
        playButton.title = n > 0 ? model.t("genres.play_selected_n", ["n": n]) : model.t("genres.play_selected")
        playButton.isEnabled = n > 0
        addButton.title = n > 0 ? model.t("genres.add_selected_n", ["n": n]) : model.t("genres.add_selected")
        addButton.isEnabled = n > 0
    }

    private func showEmpty() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        if !genres.isEmpty {
            emptyLabel.stringValue = shown.isEmpty ? t("genres.no_match") : ""
        } else if model.scanning {
            emptyLabel.stringValue = t("genres.empty_scanning")
        } else {
            emptyLabel.stringValue = model.hasServer ? t("genres.empty_configured") : t("genres.empty_unconfigured")
        }
        emptyLabel.isHidden = emptyLabel.stringValue.isEmpty
    }

    private func showScan() {
        scanButton.title = model.scanning ? model.t("common.cancel") : model.t("settings.refresh")
        scanLabel.stringValue = model.scanText
        showEmpty()
    }

    // MARK: actions

    @objc private func filterChanged() { applyFilter(keeping: Set(selectedKeys())) }

    @objc private func playSelected() {
        let keys = selectedKeys()
        guard !keys.isEmpty else { return }
        model.playGenres(keys)
    }

    /// "All": every genre.
    @objc private func playAll() {
        model.playGenres([])
    }

    /// Mixes the selected genres into the playing playlist, without stopping it.
    @objc private func addSelected() {
        addGenres(selectedKeys())
    }

    private func addGenres(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        model.run({ try $0.playlistAddGenres(keys: keys) }, done: { added in
            self.model.toast(self.model.t("playlist.added", ["n": Int(added)]))
        })
    }

    @objc private func playClicked() {
        let row = table.clickedRow
        guard row >= 0 && row < rows.count, let key = rows[row].genre?.key else { return }
        model.playGenres([key])
    }

    @objc private func scanPressed() {
        if model.scanning { model.cancelScan() } else { model.startScan() }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows[row].genre != nil
    }

    /// "Unsupported genres" is a section header across the row, never selected.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rows[row].genre == nil
    }

    /// A group row is much taller on macOS 11 and later: as tall as a genre here.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView.rowHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let genre = rows[row].genre else {
            guard case let .heading(text) = rows[row] else { return nil }
            let view = UI.cell(tableView, "heading", text, bold: true, color: .secondaryLabelColor)
            view.textField?.font = NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            return view
        }
        if tableColumn?.identifier.rawValue == "count" {
            return UI.cell(tableView, "count", L10n.formatCount(genre.count), color: .secondaryLabelColor, alignRight: true)
        }
        return UI.cell(tableView, "name", genre.display)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePlayButton() }

    // MARK: a genre's menu: add it, merge it

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard row >= 0 && row < rows.count, let genre = rows[row].genre else { return }
        menu.addItem(UI.menuItem(model.t("genres.add_to_playlist")) { [weak self] in self?.addGenres([genre.key]) })
        // "Unknown" cannot be merged, only added.
        if genre.key != unknownGenreKey {
            menu.addItem(UI.menuItem(model.t("genres.merge_into")) { [weak self] in self?.merge(genre) })
        }
    }

    /// The known genre names, read once (the list is fixed in the app).
    private var knownGenres: [String]?

    private func merge(_ genre: Genre) {
        if let known = knownGenres {
            askMerge(genre, known: known)
            return
        }
        model.run({ try $0.knownGenres() }, done: { known in
            self.knownGenres = known
            self.askMerge(genre, known: known)
        })
    }

    private func askMerge(_ genre: Genre, known: [String]) {
        let dialog = MergeDialog(model: model, from: genre, known: known, genres: genres)
        guard let into = dialog.run() else { return }
        let key = genre.key
        model.run({ try $0.mergeGenre(fromKey: key, intoDisplay: into) }, done: {
            self.model.toast(self.model.t("merge.done", ["from": genre.display, "into": into]))
        })
    }
}

/// "Merge “X” into:": a search field over the genres it can go into (ui/app.js
/// askMergeTarget); the genres with tracks first, every known one while searching.
final class MergeDialog: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let model: AppModel
    private let from: Genre
    private let known: [String]
    private let genres: [Genre]
    private let alert = NSAlert()
    private let searchField = NSSearchField()
    private var table: NSTableView!
    private var choices: [String] = []

    init(model: AppModel, from: Genre, known: [String], genres: [Genre]) {
        self.model = model
        self.from = from
        self.known = known
        self.genres = genres
        super.init()
    }

    /// The chosen genre's name; nil when cancelled.
    func run() -> String? {
        alert.messageText = model.t("merge.title", ["name": from.display])
        alert.addButton(withTitle: model.t("merge.button"))
        alert.addButton(withTitle: model.t("common.cancel"))
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        let (scroll, table) = UI.table(columns: [("name", 280)], flexible: "name")
        self.table = table
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chosen)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 250))
        searchField.frame = NSRect(x: 0, y: 226, width: 300, height: 24)
        scroll.frame = NSRect(x: 0, y: 0, width: 300, height: 218)
        box.addSubview(searchField)
        box.addSubview(scroll)
        alert.accessoryView = box
        fill()
        alert.window.initialFirstResponder = searchField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let row = table.selectedRow
        return row >= 0 && row < choices.count ? choices[row] : nil
    }

    private func fill() {
        choices = Texts.mergeChoices(known: known, genres: genres, fromKey: from.key, query: searchField.stringValue)
        table.reloadData()
        if !choices.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        alert.buttons.first?.isEnabled = !choices.isEmpty
    }

    func controlTextDidChange(_ notification: Notification) { fill() }

    /// Arrow keys in the search field move through the list.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let step: Int
        switch selector {
        case #selector(NSResponder.moveDown(_:)): step = 1
        case #selector(NSResponder.moveUp(_:)): step = -1
        default: return false
        }
        let row = table.selectedRow + step
        if row >= 0 && row < choices.count {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        return true
    }

    @objc private func chosen() {
        guard table.clickedRow >= 0 else { return }
        alert.buttons.first?.performClick(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { choices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        UI.cell(tableView, "name", choices[row])
    }
}
