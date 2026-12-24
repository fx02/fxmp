// The files that could not be played or whose tags could not be read: each
// with its path, why, how often and when; Copy path, Retry (one or all), Copy
// all, and a context menu that also copies "Artist – Title" and adds the track.

import AppKit

final class UnreadableView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let model: AppModel
    private var table: NSTableView!
    private var copyButton: NSButton!
    private var retryButton: NSButton!
    private var copyAllButton: NSButton!
    private var retryAllButton: NSButton!
    private let emptyLabel = UI.wrapping(fillsWidth: true)
    private var rows: [UnreadableRow] = []

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        model.observe(self, [.unreadable]) { [weak self] in self?.reloadIfShown() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }

    private func build() {
        copyAllButton = UI.button(t("unreadable.copy_all"), self, #selector(copyAll))
        retryAllButton = UI.button(t("unreadable.retry_all"), self, #selector(retryAll))
        copyButton = UI.button(t("unreadable.copy"), self, #selector(copySelected))
        retryButton = UI.button(t("unreadable.retry"), self, #selector(retrySelected))
        let hint = UI.wrapping(t("unreadable.hint"), fillsWidth: true)
        emptyLabel.stringValue = t("unreadable.empty")

        let (scroll, table) = UI.table(columns: [("file", 520)], flexible: "file")
        self.table = table
        table.rowHeight = 36
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let tools = UI.row([copyAllButton, retryAllButton])
        let rowTools = UI.row([copyButton, retryButton])
        let column = UI.column([tools, hint, scroll, emptyLabel, rowTools])
        for view in [hint, scroll, emptyLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
        updateButtons()
    }

    /// The list is read when the tab is shown and, while it is, when it changes.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { reload() }
    }

    private func reloadIfShown() {
        if window != nil { reload() }
    }

    private func reload() {
        model.run({ try $0.unreadable() }, done: { json in
            guard let rows = try? JSON.decode([UnreadableRow].self, json) else { return }
            let selected = Set(self.selectedRows.map { $0.id })
            self.rows = rows
            self.table.reloadData()
            self.table.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].id) }),
                                        byExtendingSelection: false)
            self.emptyLabel.isHidden = !rows.isEmpty
            self.updateButtons()
        })
    }

    private var selectedRows: [UnreadableRow] {
        table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
    }

    private func updateButtons() {
        copyAllButton.isEnabled = !rows.isEmpty
        retryAllButton.isEnabled = !rows.isEmpty
        copyButton.isEnabled = !table.selectedRowIndexes.isEmpty
        retryButton.isEnabled = !table.selectedRowIndexes.isEmpty
    }

    // MARK: actions

    private func copyAndTell(_ text: String) {
        model.toast(UI.copy(text) ? t("unreadable.copied") : t("unreadable.copy_failed"))
    }

    @objc private func copyAll() { copyAndTell(Texts.copyAllText(rows, model.l10n)) }

    @objc private func copySelected() {
        let urls = selectedRows.map { $0.url }
        guard !urls.isEmpty else { return }
        copyAndTell(urls.joined(separator: "\n"))
    }

    @objc private func retryAll() { retry(nil) }

    @objc private func retrySelected() {
        let ids = selectedRows.map { $0.id }
        guard !ids.isEmpty else { return }
        model.run({ core in
            for id in ids { try core.retryUnreadable(id: id) }
        }, done: { self.reload() }, failed: { text in
            UI.showError(text)
            self.reload()
        })
    }

    private func retry(_ id: Int64?) {
        model.run({ try $0.retryUnreadable(id: id) }, done: { self.reload() }, failed: { text in
            UI.showError(text)
            self.reload()
        })
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let file = rows[row]
        let view = UI.twoLineCell(tableView, "file", file.path, Texts.unreadableMeta(file, model.l10n))
        view.toolTip = file.message.map { "\(file.path)\n\($0)" } ?? file.path
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    /// The clicked file's menu: copy and add it (ui/app.js trackMenu), Copy path, Retry.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard row >= 0 && row < rows.count else { return }
        let file = rows[row]
        for item in model.trackMenuItems(artist: file.artist, title: file.title, year: file.year, id: file.id) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(UI.menuItem(t("menu.copy_path")) { [weak self] in self?.copyAndTell(file.url) })
        menu.addItem(UI.menuItem(t("unreadable.retry")) { [weak self] in self?.retry(file.id) })
    }
}
