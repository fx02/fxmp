// The library form, in a window of its own: name, on/off, and either an SMB
// library's main server and optional backup server, each with a connection
// test, or a local folder (chosen with the folder picker, with a check). The
// first library's servers are the settings' (saved with saveSettings), the
// others are saved with saveLibrary. A new library is read in straight away.

import AppKit

/// The fields of one server.
private final class ServerFields {
    let host = NSTextField()
    let share = NSTextField()
    let root = NSTextField()
    let username = NSTextField()
    let password = NSSecureTextField()
    let domain = NSTextField()
    let enabled: NSButton
    let testButton: NSButton
    let testLabel = UI.wrapping()
    /// The server as saved, for the password hint.
    let saved: ServerConfig?

    init(saved: ServerConfig?, model: AppModel, target: AnyObject, test: Selector) {
        self.saved = saved
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        enabled = UI.checkbox(t("settings.server_on"), nil, nil)
        testButton = UI.button(t("settings.test"), target, test)
        host.placeholderString = t("settings.host_example")
        share.placeholderString = t("settings.share_example")
        root.placeholderString = t("settings.root_example")
        domain.placeholderString = t("settings.optional")
        let server = saved ?? ServerConfig()
        host.stringValue = server.host
        share.stringValue = server.share
        root.stringValue = server.root
        username.stringValue = server.username
        domain.stringValue = server.domain ?? ""
        enabled.state = server.enabled ? .on : .off
        let keep = saved.map { !$0.username.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        password.placeholderString = keep ? t("settings.password_keep") : t("settings.password_required")
        for field in [host, share, root, username, password, domain] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        }
    }

    var isEmpty: Bool {
        [host, share, root, username, domain].allSatisfy { $0.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The form's server (ui/lib.mjs serverFromForm).
    var server: ServerConfig {
        func trimmed(_ field: NSTextField) -> String { field.stringValue.trimmingCharacters(in: .whitespaces) }
        let domainText = trimmed(domain)
        return ServerConfig(host: trimmed(host), share: trimmed(share), root: trimmed(root),
                            username: trimmed(username), domain: domainText.isEmpty ? nil : domainText,
                            enabled: enabled.state == .on)
    }

    var typedPassword: String? { password.stringValue.isEmpty ? nil : password.stringValue }

    func rows(_ t: (String, [String: Any]) -> String) -> [[NSView]] {
        func caption(_ key: String) -> NSTextField { UI.label(t(key, [:]), color: .secondaryLabelColor) }
        return [
            [NSGridCell.emptyContentView, enabled],
            [caption("settings.server"), host],
            [caption("settings.share"), share],
            [caption("settings.path"), root],
            [caption("settings.username"), username],
            [caption("settings.password"), password],
            [caption("settings.domain"), domain],
            [NSGridCell.emptyContentView, UI.row([testButton, testLabel])],
        ]
    }
}

final class LibraryEditor: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let library: LibraryInfo?
    private let isLocal: Bool
    private let panel: NSWindow
    private let pathField = NSTextField()
    private let folderLabel = UI.wrapping()
    private let nameField = NSTextField()
    private let enabledBox: NSButton
    private var primary: ServerFields!
    private var secondary: ServerFields!
    private let errorLabel = UI.wrapping("", color: .systemRed)
    private var saveButton: NSButton!
    private var onClose: (() -> Void)?

    init(model: AppModel, library: LibraryInfo?, local: Bool) {
        self.model = model
        self.library = library
        self.isLocal = local
        func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }
        enabledBox = UI.checkbox(t("libraries.enabled"), nil, nil)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                        styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        super.init()
        panel.delegate = self
        var savedPrimary: ServerConfig?
        var savedSecondary: ServerConfig?
        if case let .smb(p, s)? = library?.source {
            savedPrimary = p
            savedSecondary = s
        }
        if case let .local(path)? = library?.source { pathField.stringValue = path }
        pathField.placeholderString = "/Volumes/…"
        pathField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        primary = ServerFields(saved: savedPrimary, model: model, target: self, test: #selector(testPrimary))
        secondary = ServerFields(saved: savedSecondary, model: model, target: self, test: #selector(testSecondary))
        nameField.stringValue = library?.name ?? ""
        nameField.placeholderString = library.map {
            Texts.libraryName(LibraryNaming(id: $0.id, name: "", source: $0.source), model.l10n)
        }
        enabledBox.state = (library?.enabled ?? true) ? .on : .off
        build()
    }

    private func build() {
        let t = { (key: String, params: [String: Any]) in self.model.t(key, params) }
        let heading: String
        if let library = library {
            let name = Texts.libraryName(LibraryNaming(id: library.id, name: library.name, source: library.source), model.l10n)
            heading = model.t("libraries.editing", ["name": name])
        } else {
            heading = model.t(isLocal ? "libraries.new_local" : "libraries.new_smb")
        }
        panel.title = heading
        func section(_ key: String) -> NSTextField { UI.label(model.t(key), bold: true) }

        var rows: [[NSView]] = [
            [UI.label(model.t("libraries.name"), color: .secondaryLabelColor), nameField],
            [NSGridCell.emptyContentView, enabledBox],
        ]
        var sections: [Int] = []
        if isLocal {
            let choose = UI.button(model.t("libraries.choose_folder"), self, #selector(chooseFolder))
            let check = UI.button(model.t("libraries.test_folder"), self, #selector(testFolder))
            rows.append([UI.label(model.t("libraries.folder"), color: .secondaryLabelColor), pathField])
            rows.append([NSGridCell.emptyContentView, UI.row([choose, check])])
            rows.append([NSGridCell.emptyContentView, folderLabel])
            folderLabel.preferredMaxLayoutWidth = 300
        } else {
            for (key, fields) in [("settings.main_server", primary!), ("settings.backup_server", secondary!)] {
                sections.append(rows.count)
                rows.append([section(key), NSGridCell.emptyContentView])
                rows += fields.rows(t)
            }
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for index in sections { grid.row(at: index).topPadding = 10 }

        saveButton = UI.button(model.t("settings.save"), self, #selector(save))
        saveButton.keyEquivalent = "\r"
        let cancel = UI.button(model.t("common.cancel"), self, #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        let buttons = UI.row([errorLabel, cancel, saveButton])
        buttons.distribution = .fill
        let column = UI.column([UI.label(heading, size: 14, bold: true), grid, buttons], spacing: 12)
        buttons.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        errorLabel.preferredMaxLayoutWidth = 300
        errorLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSView()
        UI.fill(content, with: column, inset: 20)
        panel.contentView = content
        // As tall as the form: a local folder's is much shorter than a server's.
        let fitting = content.fittingSize
        panel.setContentSize(NSSize(width: max(520, fitting.width), height: fitting.height))
    }

    /// Shows the form over `window` (not as a panel: a panel would keep the app
    /// from quitting).
    func present(on window: NSWindow, closed: @escaping () -> Void) {
        onClose = closed
        let frame = window.frame
        panel.setFrameTopLeftPoint(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - 40))
        bringToFront()
    }

    func bringToFront() {
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func close() { panel.close() }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }

    // MARK: local folder

    @objc private func chooseFolder() {
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = false
        open.canCreateDirectories = false
        open.message = model.t("libraries.choose_folder_title")
        open.prompt = model.t("libraries.choose_folder").replacingOccurrences(of: "…", with: "")
        let typed = pathField.stringValue.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { open.directoryURL = URL(fileURLWithPath: typed, isDirectory: true) }
        open.beginSheetModal(for: panel) { response in
            guard response == .OK, let url = open.url else { return }
            self.pathField.stringValue = url.path
            if self.nameField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
                self.nameField.placeholderString = url.lastPathComponent
            }
            self.testFolder()
        }
    }

    @objc private func testFolder() {
        let path = pathField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else {
            showFolder(model.t("err.missing_folder"), ok: false)
            return
        }
        showFolder(model.t("settings.testing"), ok: nil)
        model.run({ try $0.testFolder(path: path) }, done: { json in
            let status = JSON.string(json) ?? ""
            self.showFolder(status == "ok" ? self.model.t("libraries.folder_ok") : Texts.connMessage(status, self.model.l10n),
                            ok: status == "ok")
        }, failed: { text in self.showFolder(text, ok: false) })
    }

    private func showFolder(_ text: String, ok: Bool?) {
        folderLabel.stringValue = text
        folderLabel.textColor = ok == nil ? .secondaryLabelColor : (ok! ? .systemGreen : .systemRed)
    }

    // MARK: test

    @objc private func testPrimary() { test(primary, which: "primary") }
    @objc private func testSecondary() { test(secondary, which: "secondary") }

    private func test(_ fields: ServerFields, which: String) {
        let server = fields.server
        if server.host.isEmpty || server.username.isEmpty {
            show(fields, model.t("settings.test_missing"), ok: false)
            return
        }
        guard let json = try? JSON.encode(server) else { return }
        // A new library (id 0) has no saved password to fall back on.
        let id = library?.id ?? 0
        let password = fields.typedPassword
        show(fields, model.t("settings.testing"), ok: nil)
        fields.testButton.isEnabled = false
        model.run({ try $0.testConnection(library: id, which: which, serverJson: json, password: password) },
                  done: { result in
            fields.testButton.isEnabled = true
            let status = JSON.string(result) ?? ""
            self.show(fields, status == "ok" ? self.model.t("settings.test_ok") : Texts.connMessage(status, self.model.l10n),
                      ok: status == "ok")
        }, failed: { text in
            fields.testButton.isEnabled = true
            self.show(fields, text, ok: false)
        })
    }

    private func show(_ fields: ServerFields, _ text: String, ok: Bool?) {
        fields.testLabel.stringValue = text
        fields.testLabel.textColor = ok == nil ? .secondaryLabelColor : (ok! ? .systemGreen : .systemRed)
    }

    // MARK: save

    @objc private func save() {
        errorLabel.stringValue = ""
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        let enabled = enabledBox.state == .on
        let isNew = library == nil
        let failed = { (text: String) in
            self.saveButton.isEnabled = true
            self.errorLabel.stringValue = text
        }
        let saved = { (_: String) in
            self.model.toast(self.model.t("libraries.saved"))
            self.model.reloadLibraries()
            // A new library: read it in straight away (ui/app.js does the same).
            if isNew && enabled && !self.model.scanning { self.model.startScan() }
            self.close()
        }
        if isLocal {
            let path = pathField.stringValue.trimmingCharacters(in: .whitespaces)
            if path.isEmpty {
                errorLabel.stringValue = model.t("err.missing_folder")
                return
            }
            let local = Library(id: library?.id ?? 0, name: name, enabled: enabled, source: .local(path: path))
            guard let json = try? JSON.encode(local) else { return }
            saveButton.isEnabled = false
            model.run({ try $0.saveLibrary(libraryJson: json, primaryPassword: nil, secondaryPassword: nil) },
                      done: saved, failed: failed)
            return
        }
        let primaryServer = primary.server
        let secondaryServer = secondary.isEmpty ? nil : secondary.server
        if !primaryServer.enabled && !(secondaryServer?.enabled ?? false) {
            errorLabel.stringValue = model.t("settings.no_server_on")
            return
        }
        let primaryPassword = primary.typedPassword
        let secondaryPassword = secondaryServer == nil ? nil : secondary.typedPassword
        saveButton.isEnabled = false
        if library?.id == mainLibraryId {
            model.run({ core -> Void in
                let json = try core.settings()
                guard var settings = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
                settings["primary"] = try LibraryEditor.object(primaryServer)
                settings["secondary"] = try secondaryServer.map(LibraryEditor.object) ?? NSNull()
                settings["default_library_name"] = name
                settings["default_library_enabled"] = enabled
                let data = try JSONSerialization.data(withJSONObject: settings)
                try core.saveSettings(settingsJson: String(decoding: data, as: UTF8.self),
                                      primaryPassword: primaryPassword, secondaryPassword: secondaryPassword)
            }, done: {
                self.model.reloadSettings()
                saved("")
            }, failed: failed)
            return
        }
        let smb = Library(id: library?.id ?? 0, name: name, enabled: enabled,
                          source: .smb(primary: primaryServer, secondary: secondaryServer))
        guard let json = try? JSON.encode(smb) else { return }
        model.run({ try $0.saveLibrary(libraryJson: json, primaryPassword: primaryPassword,
                                       secondaryPassword: secondaryPassword) },
                  done: saved, failed: failed)
    }

    private static func object(_ server: ServerConfig) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(try JSON.encode(server).utf8))
    }
}
