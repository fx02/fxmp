// The playlist: every entry, loaded page by page as it scrolls into view; a
// text filter, Randomize, Remove and Show current.

import AppKit

final class PlaylistView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let pageSize = 200

    private let model: AppModel
    private let titleLabel = UI.label("", bold: true)
    private let countLabel = UI.label("", color: .secondaryLabelColor)
    private let filterField = NSSearchField()
    private var table: NSTableView!
    private var removeButton: NSButton!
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
        let current = UI.button(t("playlist.show_current"), self, #selector(showCurrent))

        let (scroll, table) = UI.table(columns: [("track", 420), ("length", 70)], flexible: "track")
        self.table = table
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let header = UI.row([titleLabel, countLabel])
        let tools = UI.row([filterField, randomize, removeButton, current])
        let column = UI.column([header, tools, scroll, emptyLabel])
        for view in [header, tools, scroll, emptyLabel] {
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
        })
    }

    private func showCounts(_ page: PlaylistPage) {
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
    }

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
}
