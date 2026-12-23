// The playlist: every entry, loaded page by page as it scrolls into view; a
// text filter, Randomize, Remove, Move up/down (or drag, without a filter),
// a double-click plays an entry, Show current and Export.

import AppKit

final class PlaylistView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let pageSize = 200
    private static let rowType = NSPasteboard.PasteboardType("hr.pvt.fxmp.native.playlist-row")

    private let model: AppModel
    private let titleLabel = UI.label("", bold: true)
    private let countLabel = UI.label("", color: .secondaryLabelColor)
    private let filterField = NSSearchField()
    private var table: NSTableView!
    private var removeButton: NSButton!
    private var upButton: NSButton!
    private var downButton: NSButton!
    /// The playlist index to select once the list shows it (after a move).
    private var selectAfterLoad: Int?
    private let emptyLabel = UI.wrapping()

    /// Rows of the filtered playlist by row number, as far as loaded.
    private var rows: [Int: PlaylistRow] = [:]
    private var total = 0
    private var currentIndex: Int?
    private var loading = Set<Int>()
    /// Bumped on every reload, so pages of an older one are dropped.
    private var generation = 0

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        model.observe(self, [.playlist]) { [weak self] in self?.reload() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        filterField.placeholderString = t("playlist.filter")
        filterField.target = self
        filterField.action = #selector(filterChanged)
        let randomize = UI.button(t("playlist.randomize"), self, #selector(randomize), tip: t("playlist.randomize_title"))
        removeButton = UI.button(t("playlist.remove"), self, #selector(removeSelected))
        upButton = UI.button("▲", self, #selector(moveEntryUp), tip: t("playlist.move_up"))
        downButton = UI.button("▼", self, #selector(moveEntryDown), tip: t("playlist.move_down"))
        let current = UI.button(t("playlist.show_current"), self, #selector(showCurrent))
        let export = UI.button(t("playlist.export"), self, #selector(exportPlaylist), tip: t("playlist.export_title"))

        let (scroll, table) = UI.table(columns: [("track", 420), ("length", 70)], flexible: "track")
        self.table = table
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.registerForDraggedTypes([PlaylistView.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        filterField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UI.row([titleLabel, countLabel])
        let search = UI.row([filterField, current])
        let tools = UI.row([randomize, removeButton, upButton, downButton, export])
        let column = UI.column([header, search, tools, scroll, emptyLabel])
        for view in [header, search, scroll, emptyLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
        updateButtons()
    }

    private var filterJson: String? {
        let text = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["text": text]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func reload() {
        generation += 1
        loading.removeAll()
        load(offset: 0, replacing: true)
    }

    /// Loads the page at `offset`; `replacing` starts the list afresh with it.
    private func load(offset: Int, replacing: Bool = false) {
        guard !loading.contains(offset) else { return }
        loading.insert(offset)
        let filter = filterJson
        let generation = self.generation
        model.run({ try $0.playlist(offset: UInt64(offset), limit: UInt64(PlaylistView.pageSize), filterJson: filter) },
                  done: { json in
            guard generation == self.generation else { return }
            self.loading.remove(offset)
            guard let page = try? JSON.decode(PlaylistPage.self, json) else { return }
            if replacing { self.rows.removeAll() }
            for (i, row) in page.rows.enumerated() { self.rows[page.offset + i] = row }
            var moved: Int?
            if let index = self.selectAfterLoad,
               let row = self.rows.first(where: { $0.value.index == index })?.key {
                self.selectAfterLoad = nil
                moved = row
            }
            self.currentIndex = page.currentIndex
            if replacing || page.total != self.total {
                self.total = page.total
                self.table.reloadData()
                self.showCounts(page)
            } else {
                let end = min(self.total, page.offset + page.rows.count)
                if end > page.offset {
                    self.table.reloadData(forRowIndexes: IndexSet(integersIn: page.offset..<end),
                                          columnIndexes: IndexSet(integersIn: 0..<self.table.numberOfColumns))
                }
            }
            if let row = moved {
                self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.table.scrollRowToVisible(row)
            }
            self.updateButtons()
        })
    }

    private func showCounts(_ page: PlaylistPage) {
        count = page.count
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        titleLabel.stringValue = page.title
        countLabel.stringValue = page.total == page.count
            ? t("playlist.count", ["n": page.count])
            : t("playlist.count_filtered", ["shown": page.total, "n": page.count])
        if page.count == 0 {
            emptyLabel.stringValue = t("playlist.empty")
        } else if page.total == 0 {
            emptyLabel.stringValue = t("playlist.no_match")
        } else {
            emptyLabel.stringValue = ""
        }
        emptyLabel.isHidden = emptyLabel.stringValue.isEmpty
        updateButtons()
    }

    private func updateButtons() {
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        let one = table.selectedRowIndexes.count == 1 ? rows[table.selectedRow] : nil
        upButton.isEnabled = one.flatMap { Texts.moveTarget(index: $0.index, up: true, count: count) } != nil
        downButton.isEnabled = one.flatMap { Texts.moveTarget(index: $0.index, up: false, count: count) } != nil
    }

    /// Entries in the whole playlist (the filter aside).
    private var count = 0

    // MARK: actions

    @objc private func filterChanged() { reload() }

    @objc private func randomize() { model.run({ try $0.playlistRandomize() }) }

    @objc private func removeSelected() {
        // From the end, so the indexes before stay valid.
        let entries = table.selectedRowIndexes.compactMap { rows[$0] }.sorted { $0.index > $1.index }
        guard !entries.isEmpty else { return }
        model.run({ core in
            for entry in entries {
                try core.playlistRemove(index: UInt64(entry.index), id: entry.id)
            }
        })
    }

    @objc private func moveEntryUp() { move(up: true) }
    @objc private func moveEntryDown() { move(up: false) }

    private func move(up: Bool) {
        guard table.selectedRowIndexes.count == 1, let entry = rows[table.selectedRow],
              let to = Texts.moveTarget(index: entry.index, up: up, count: count) else { return }
        move(entry, to: to)
    }

    private func move(_ entry: PlaylistRow, to: Int) {
        selectAfterLoad = to
        model.run({ try $0.playlistMove(from: UInt64(entry.index), to: UInt64(to), id: entry.id) },
                  failed: { text in
            self.selectAfterLoad = nil
            UI.showError(text)
        })
    }

    @objc private func playClicked() {
        let row = table.clickedRow
        guard row >= 0, let entry = rows[row] else { return }
        model.run({ try $0.playlistJump(index: UInt64(entry.index), id: entry.id) })
    }

    // MARK: export

    @objc private func exportPlaylist() {
        let filter = filterJson
        model.run({ core -> (ExportHint, Int?) in
            let hint = try JSON.decode(ExportHint.self, try core.playlistExportHint())
            guard let filter = filter else { return (hint, nil) }
            let page = try JSON.decode(PlaylistPage.self, try core.playlist(offset: 0, limit: 1, filterJson: filter))
            return (hint, page.total)
        }, done: { hint, filtered in self.askExport(hint, filtered: filtered, filter: filter) })
    }

    private func askExport(_ hint: ExportHint, filtered: Int?, filter: String?) {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        if filtered == 0 {
            UI.showError(t("err.filter_empty"))
            return
        }
        let alert = NSAlert()
        alert.messageText = t("playlist.export_title")
        alert.informativeText = t("playlist.export_text", ["folder": hint.musicFolder])
        alert.addButton(withTitle: t("playlist.export_save"))
        alert.addButton(withTitle: t("common.cancel"))
        var onlyFiltered: NSButton?
        if let filtered = filtered {
            let box = UI.checkbox(t("playlist.export_only_filtered", ["n": filtered]), nil, nil)
            box.state = .on
            box.sizeToFit()
            alert.accessoryView = box
            onlyFiltered = box
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let useFilter = onlyFiltered?.state == .on ? filter : nil

        let save = NSSavePanel()
        save.title = t("playlist.export_title")
        save.nameFieldStringValue = Texts.exportFileName(hint.fileStem, Date())
        save.allowedFileTypes = ["m3u8"]
        save.canCreateDirectories = true
        if let dir = hint.defaultDir { save.directoryURL = URL(fileURLWithPath: dir, isDirectory: true) }
        guard save.runModal() == .OK, let url = save.url else { return }
        let path = url.path
        model.run({ try JSON.decode(Exported.self, try $0.playlistExport(path: path, filterJson: useFilter)) },
                  done: { done in self.model.toast(t("playlist.exported", ["n": done.count, "path": done.path])) })
    }

    @objc private func showCurrent() {
        // Without a filter, the current entry's index is its row.
        guard let index = currentIndex else { return }
        if !filterField.stringValue.isEmpty {
            filterField.stringValue = ""
            reload()
            return
        }
        table.scrollRowToVisible(min(total - 1, index + 5))
        table.scrollRowToVisible(index)
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { total }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let isLength = tableColumn?.identifier.rawValue == "length"
        guard let entry = rows[row] else {
            load(offset: row / PlaylistView.pageSize * PlaylistView.pageSize)
            return UI.cell(tableView, isLength ? "length" : "track", isLength ? "" : "…", color: .tertiaryLabelColor)
        }
        let current = entry.state == "current"
        let color: NSColor = entry.state == "played" ? .secondaryLabelColor : .labelColor
        if isLength {
            let text = entry.durationMs.map { Texts.formatTime($0) } ?? ""
            return UI.cell(tableView, "length", text, bold: current, color: .secondaryLabelColor, alignRight: true)
        }
        let label = "\(entry.index + 1). " + Texts.trackLabel(artist: entry.artist, title: entry.title, year: entry.year)
        let view = UI.cell(tableView, "track", label, bold: current, color: color)
        view.toolTip = entry.manual ? model.t("playlist.manual_row") : nil
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    // MARK: drag to move (without a filter, rows are the playlist's indexes)

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard filterJson == nil, let entry = rows[row] else { return nil }
        let item = NSPasteboardItem()
        item.setString("\(entry.index):\(entry.id)", forType: PlaylistView.rowType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard (info.draggingSource as? NSTableView) === table, filterJson == nil else { return [] }
        if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let items = info.draggingPasteboard.pasteboardItems, items.count == 1,
              let text = items[0].string(forType: PlaylistView.rowType) else { return false }
        let parts = text.split(separator: ":").compactMap { Int64($0) }
        guard parts.count == 2, let entry = rows[Int(parts[0])], entry.id == parts[1] else { return false }
        // Dropped above `row`: below itself, everything after it moves up by one.
        let to = min(max(0, row > entry.index ? row - 1 : row), count - 1)
        guard to != entry.index else { return false }
        move(entry, to: to)
        return true
    }
}
