// The genres: a filterable list, several can be selected and played; the
// library scan (refresh, cancel, progress).

import AppKit

final class GenresView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: AppModel
    private var genres: [Genre] = []
    private var shown: [Genre] = []
    private let filterField = NSSearchField()
    private var table: NSTableView!
    private var playButton: NSButton!
    private var addButton: NSButton!
    private var scanButton: NSButton!
    private let scanLabel = UI.wrapping()
    private let emptyLabel = UI.wrapping()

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
        scanButton = UI.button(t("settings.refresh"), self, #selector(scanPressed))

        let (scroll, table) = UI.table(columns: [("name", 360), ("count", 80)], flexible: "name")
        self.table = table
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let top = UI.row([filterField, playButton, addButton])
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
            self.genres = (try? JSON.decode([Genre].self, json)) ?? []
            self.applyFilter(keeping: selected)
        })
    }

    private func applyFilter(keeping selected: Set<String>) {
        let query = foldForSearch(filterField.stringValue)
        shown = query.isEmpty ? genres : genres.filter { foldForSearch($0.display).contains(query) }
        table.reloadData()
        let rows = IndexSet(shown.indices.filter { selected.contains(shown[$0].key) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        updatePlayButton()
        showEmpty()
    }

    private func selectedKeys() -> [String] {
        table.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0].key : nil }
    }

    private func updatePlayButton() {
        let n = table.selectedRowIndexes.count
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
        model.run({ try $0.playGenres(keys: keys) })
    }

    /// Mixes the selected genres into the playing playlist, without stopping it.
    @objc private func addSelected() {
        let keys = selectedKeys()
        guard !keys.isEmpty else { return }
        model.run({ try $0.playlistAddGenres(keys: keys) }, done: { added in
            self.model.toast(self.model.t("playlist.added", ["n": Int(added)]))
        })
    }

    @objc private func playClicked() {
        let row = table.clickedRow
        guard row >= 0 && row < shown.count else { return }
        let key = shown[row].key
        model.run({ try $0.playGenres(keys: [key]) })
    }

    @objc private func scanPressed() {
        if model.scanning { model.cancelScan() } else { model.startScan() }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let genre = shown[row]
        if tableColumn?.identifier.rawValue == "count" {
            return UI.cell(tableView, "count", L10n.formatCount(genre.count), color: .secondaryLabelColor, alignRight: true)
        }
        return UI.cell(tableView, "name", genre.display)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePlayButton() }
}
