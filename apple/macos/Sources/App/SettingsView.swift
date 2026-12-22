// Settings: the libraries (add an SMB server, edit, switch on/off, remove, test
// the connection, refresh) and the language.

import AppKit

final class SettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: AppModel
    private weak var hostWindow: NSWindow?
    private var table: NSTableView!
    private var editButton: NSButton!
    private var removeButton: NSButton!
    private var testButton: NSButton!
    private let testLabel = UI.wrapping()
    private let languagePopup = NSPopUpButton()
    private var editor: LibraryEditor?

    init(model: AppModel, window: NSWindow?) {
        self.model = model
        self.hostWindow = window
        super.init(frame: .zero)
        build()
        model.observe(self, [.libraries]) { [weak self] in
            self?.table.reloadData()
            self?.updateButtons()
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let title = UI.label(t("libraries.title"), size: 14, bold: true)
        let note = UI.wrapping(t("libraries.note"))
        let (scroll, table) = UI.table(columns: [("enabled", 50), ("name", 180), ("location", 260), ("tracks", 90)], flexible: "location")
        self.table = table
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editSelected)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        let preferred = scroll.heightAnchor.constraint(equalToConstant: 140)
        preferred.priority = .defaultLow
        preferred.isActive = true

        let add = UI.button(t("libraries.add_smb"), self, #selector(addSmb))
        editButton = UI.button(t("libraries.edit"), self, #selector(editSelected))
        removeButton = UI.button(t("libraries.remove"), self, #selector(removeSelected))
        testButton = UI.button(t("settings.test"), self, #selector(testSelected))
        let refresh = UI.button(t("settings.refresh"), self, #selector(refresh))
        let buttons = UI.row([add, editButton, removeButton, testButton, refresh])

        let languageLabel = UI.label(t("settings.language"), size: 14, bold: true)
        for code in L10n.languages {
            languagePopup.addItem(withTitle: code)
            languagePopup.lastItem?.representedObject = code
        }
        fillLanguageNames()
        languagePopup.target = self
        languagePopup.action = #selector(languageChosen)

        let column = UI.column([title, note, scroll, buttons, testLabel, languageLabel, languagePopup])
        column.setCustomSpacing(20, after: buttons)
        for view in [note, scroll, testLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
        testLabel.isHidden = true
        updateButtons()
    }

    /// Each language by its own name ("English", "Hrvatski").
    private func fillLanguageNames() {
        let folder = Bundle.main.resourceURL!.appendingPathComponent("locales")
        for item in languagePopup.itemArray {
            guard let code = item.representedObject as? String else { continue }
            item.title = L10n(lang: code, folder: folder).languageName()
            if code == model.l10n.lang { languagePopup.select(item) }
        }
    }

    private var selected: LibraryInfo? {
        let row = table.selectedRow
        return row >= 0 && row < model.libraries.count ? model.libraries[row] : nil
    }

    private func updateButtons() {
        let library = selected
        editButton.isEnabled = library != nil
        removeButton.isEnabled = library != nil && library!.id != mainLibraryId
        if case .smb? = library?.source { testButton.isEnabled = true } else { testButton.isEnabled = false }
    }

    private func name(_ library: LibraryInfo) -> String {
        Texts.libraryName(LibraryNaming(id: library.id, name: library.name, source: library.source), model.l10n)
    }

    // MARK: actions

    @objc private func addSmb() { openEditor(nil) }

    func addLibrary() { openEditor(nil) }

    @objc private func editSelected() {
        guard let library = selected else { return }
        if case .local = library.source {
            UI.showError(model.t("libraries.type_local") + ": " + library.location)
            return
        }
        openEditor(library)
    }

    private func openEditor(_ library: LibraryInfo?) {
        guard let window = hostWindow else { return }
        if let open = editor {
            open.bringToFront()
            return
        }
        let editor = LibraryEditor(model: model, library: library)
        self.editor = editor
        editor.present(on: window) { [weak self] in self?.editor = nil }
    }

    @objc private func removeSelected() {
        guard let library = selected, library.id != mainLibraryId else { return }
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        let text = t("libraries.remove_text", ["tracks": t("libraries.tracks", ["n": library.tracks])])
        guard UI.confirm(t("libraries.remove_title", ["name": name(library)]), text,
                         ok: t("libraries.remove_button"), cancel: t("common.cancel"), window: hostWindow) else { return }
        let id = library.id
        model.run({ try $0.removeLibrary(id: id) })
    }

    @objc private func testSelected() {
        guard let library = selected else { return }
        let id = library.id
        testLabel.isHidden = false
        testLabel.stringValue = model.t("settings.testing")
        testLabel.textColor = .secondaryLabelColor
        testButton.isEnabled = false
        model.run({ try $0.testConnection(library: id, which: "primary", serverJson: nil, password: nil) },
                  done: { json in
            let status = JSON.string(json) ?? ""
            self.testLabel.stringValue = "\(self.name(library)): " +
                (status == "ok" ? self.model.t("settings.test_ok") : Texts.connMessage(status, self.model.l10n))
            self.testLabel.textColor = status == "ok" ? .systemGreen : .systemRed
            self.updateButtons()
        }, failed: { text in
            self.testLabel.stringValue = text
            self.testLabel.textColor = .systemRed
            self.updateButtons()
        })
    }

    @objc private func refresh() { model.startScan() }

    @objc private func toggleEnabled(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard row >= 0 && row < model.libraries.count else { return }
        let id = model.libraries[row].id
        let on = sender.state == .on
        model.run({ try $0.setLibraryEnabled(id: id, enabled: on) }, failed: { text in
            UI.showError(text)
            self.model.reloadLibraries()
        })
    }

    @objc private func languageChosen() {
        guard let code = languagePopup.selectedItem?.representedObject as? String else { return }
        model.setLanguage(code)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { model.libraries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let library = model.libraries[row]
        switch tableColumn?.identifier.rawValue {
        case "enabled":
            let box = UI.checkbox("", self, #selector(toggleEnabled(_:)))
            box.state = library.enabled ? .on : .off
            box.toolTip = model.t("libraries.enabled")
            return box
        case "location":
            return UI.cell(tableView, "location", library.location, color: .secondaryLabelColor)
        case "tracks":
            return UI.cell(tableView, "tracks", model.t("libraries.tracks", ["n": library.tracks]),
                           color: .secondaryLabelColor, alignRight: true)
        default:
            return UI.cell(tableView, "name", name(library), color: library.enabled ? .labelColor : .secondaryLabelColor)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
        testLabel.stringValue = ""
        testLabel.isHidden = true
    }
}
