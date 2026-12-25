// The playlist: every entry, loaded page by page as it scrolls into view;
// filters by text, genre and year (Play filtered makes them the playlist),
// Randomize, Remove, Move up/down (or drag, without a filter), a double-click
// plays an entry, Show current, Export and New empty playlist; each row's menu
// copies the track or adds it again.

import AppKit

final class PlaylistView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static let pageSize = 200
    private static let rowType = NSPasteboard.PasteboardType("hr.pvt.fxmp.playlist-row")

    private let model: AppModel
    private let titleLabel = UI.label("", bold: true)
    private let countLabel = UI.label("", color: .secondaryLabelColor)
    private let filterField = NSSearchField()
    private var table: NSTableView!
    private var removeButton: NSButton!
    private var upButton: NSButton!
    private var downButton: NSButton!
    private var playFilteredButton: NSButton!
    private var exportButton: NSButton!
    private let genreButton = PopoverButton()
    private lazy var genrePicker = GenrePicker(l10n: { [unowned self] in self.model.l10n }) { [weak self] keys in
        self?.chosenGenres = keys
        self?.filterChanged()
    }
    private let yearFromPopup = NSPopUpButton()
    private let yearToPopup = NSPopUpButton()
    private var unknownYearBox: NSButton!
    /// The genres chosen in the genre filter (keys).
    private var chosenGenres: [String] = []
    private var facets: PlaylistFacets?
    /// The playlist version the facets were read for.
    private var facetsFor: [UInt64] = []
    /// The playlist index to select once the list shows it (after a move).
    private var selectAfterLoad: Int?
    /// Show the current track once the list without the filter is there.
    private var showsCurrentAfterLoad = false
    private let emptyLabel = UI.wrapping(fillsWidth: true)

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
        exportButton = UI.button(t("playlist.export"), self, #selector(exportPlaylist), tip: t("playlist.export_title"))
        playFilteredButton = UI.button(t("playlist.play_filtered"), self, #selector(playFiltered))
        let newButton = UI.button(t("playlist.new"), self, #selector(newPlaylist))
        genreButton.onOpen = { [weak self] in
            guard let self = self else { return }
            self.genrePicker.open(from: self.genreButton)
        }
        genreButton.toolTip = t("genres.filter")
        genreButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        genreButton.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        for (popup, key) in [(yearFromPopup, "playlist.year_from"), (yearToPopup, "playlist.year_to")] {
            popup.target = self
            popup.action = #selector(yearChosen)
            popup.toolTip = t(key)
        }
        unknownYearBox = UI.checkbox(t("playlist.unknown_year"), self, #selector(filterChanged))
        let manualHint = UI.wrapping(t("playlist.manual_hint"), fillsWidth: true)

        let (scroll, table) = UI.table(columns: [("track", 420), ("length", 70)], flexible: "track")
        self.table = table
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.keys.onReturn = { [weak self] in self.map { $0.play(row: $0.table.selectedRow) } }
        table.keys.onDelete = { [weak self] in self?.removeSelected() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        table.registerForDraggedTypes([PlaylistView.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        filterField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UI.row([titleLabel, countLabel])
        let search = UI.row([filterField, current])
        let filters = UI.row([genreButton, yearFromPopup, UI.label("–"), yearToPopup, unknownYearBox])
        let actions = UI.row([randomize, playFilteredButton, exportButton, newButton])
        let tools = UI.row([removeButton, upButton, downButton])
        let column = UI.column([search, filters, header, actions, manualHint, tools, scroll, emptyLabel])
        for view in [header, search, scroll, emptyLabel, manualHint] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        filters.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        UI.fill(self, with: column, inset: 12)
        showFacets()
        updateButtons()
    }

    // MARK: filters (they narrow what is shown and exported, never the play order)

    private var filter: QueueFilter? {
        func year(_ popup: NSPopUpButton) -> Int? { popup.selectedItem?.representedObject as? Int }
        return QueueFilter.make(text: filterField.stringValue, genres: chosenGenres, from: year(yearFromPopup),
                                to: year(yearToPopup), unknownYear: unknownYearBox.state == .on)
    }

    private var filterJson: String? { filter?.json }

    private func loadFacets() {
        model.run({ try $0.playlistFacets() }, done: { json in
            guard let facets = try? JSON.decode(PlaylistFacets.self, json) else { return }
            self.facets = facets
            let keys = Set(facets.genres.map { $0.key })
            let kept = self.chosenGenres.filter { keys.contains($0) }
            self.showFacets()
            if kept.count != self.chosenGenres.count {
                self.chosenGenres = kept
                self.filterChanged()
            }
        }, failed: { text in NSLog("fxmp: %@", text) })
    }

    /// The genre and year choices of the playlist, keeping what is chosen.
    private func showFacets() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let genres = Texts.facetGenres(facets, model.l10n)
        genreButton.show(title: Texts.genresSummary(chosenGenres, genres, model.l10n))
        genrePicker.update(genres, chosen: chosenGenres)
        let years = (facets?.years ?? []).map { $0.year }.sorted()
        for (popup, key) in [(yearFromPopup, "playlist.year_from"), (yearToPopup, "playlist.year_to")] {
            let was = popup.selectedItem?.representedObject as? Int
            popup.removeAllItems()
            popup.addItem(withTitle: t(key))
            for year in years {
                popup.addItem(withTitle: String(year))
                popup.lastItem?.representedObject = year
            }
            if let was = was, let index = years.firstIndex(of: was) { popup.selectItem(at: index + 1) }
        }
    }

    @objc private func yearChosen() { filterChanged() }

    /// For screenshots: the genre filter opened once the genres are read, two ticked.
    func openGenreFilterForScreenshot() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            self.chosenGenres = Array((self.facets?.genres ?? []).prefix(2).map { $0.key })
            self.filterChanged()
            self.genrePicker.open(from: self.genreButton)
        }
    }

    private func clearFilters() {
        filterField.stringValue = ""
        yearFromPopup.selectItem(at: 0)
        yearToPopup.selectItem(at: 0)
        unknownYearBox.state = .off
        chosenGenres = []
        filterChanged()
    }

    /// "Play filtered": what the filters leave becomes the playlist, then all of it shows.
    @objc private func playFiltered() {
        guard let filter = filterJson else { return }
        model.replacingPlaylist {
            self.model.run({ try $0.playlistPlayFiltered(filterJson: filter) }, done: { self.clearFilters() })
        }
    }

    @objc private func newPlaylist() {
        func t(_ key: String) -> String { model.t(key) }
        guard UI.confirm(t("playlist.new_title"), t("playlist.new_text"), ok: t("playlist.new_button"),
                         cancel: t("common.cancel"), window: window) else { return }
        model.run({ try $0.playlistNew() })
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
            if page.version != self.facetsFor {
                self.facetsFor = page.version
                self.loadFacets()
            }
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
            if self.showsCurrentAfterLoad {
                self.showsCurrentAfterLoad = false
                self.showCurrent()
            }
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
            emptyLabel.stringValue = t("playlist.empty_double")
        } else if page.total == 0 {
            emptyLabel.stringValue = t("playlist.no_match")
        } else {
            emptyLabel.stringValue = ""
        }
        emptyLabel.isHidden = emptyLabel.stringValue.isEmpty
        playFilteredButton.isEnabled = filter != nil && page.total > 0
        exportButton.isEnabled = page.total > 0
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

    @objc private func filterChanged() {
        showFacets()
        reload()
    }

    @objc private func randomize() { model.run({ try $0.playlistRandomize() }) }

    @objc private func removeSelected() {
        // From the end, so the indexes before stay valid.
        let entries = table.selectedRowIndexes.compactMap { rows[$0] }.sorted { $0.index > $1.index }
        guard let first = entries.last?.index else { return }
        // The entry that takes their place is selected, for the next Delete.
        selectAfterLoad = count > entries.count ? min(first, count - entries.count - 1) : nil
        model.run({ core in
            for entry in entries {
                try core.playlistRemove(index: UInt64(entry.index), id: entry.id)
            }
        }, failed: { text in
            self.selectAfterLoad = nil
            UI.showError(text)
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

    @objc private func playClicked() { play(row: table.clickedRow) }

    private func play(row: Int) {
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

    /// Scrolls to the current track and selects it; a filter is cleared first.
    @objc func showCurrent() {
        // Without a filter, the current entry's index is its row.
        guard let index = currentIndex else { return }
        if filter != nil {
            showsCurrentAfterLoad = true
            clearFilters()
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

    /// The clicked entry's menu: copy, Play next / Add to end, Remove.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard row >= 0, let entry = rows[row] else { return }
        for item in model.trackMenuItems(artist: entry.artist, title: entry.title, year: entry.year, id: entry.id) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(UI.menuItem(model.t("playlist.remove")) { [weak self] in
            self?.model.run({ try $0.playlistRemove(index: UInt64(entry.index), id: entry.id) })
        })
    }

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
