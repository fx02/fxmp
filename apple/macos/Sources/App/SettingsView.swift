// Settings, in a scroll view: the libraries (add an SMB server or a local
// folder, edit, switch on/off, remove, test, refresh), playback (output device,
// crossfade, normalization, all speakers, the headset's sample rate after
// calls, resume, what happens while the microphone is in use), general switches
// (notifications, start at login, keep in the menu bar, slider style, player
// look, default lookup service), the banned tracks, the genre merges, the language and the danger zone (reset
// the settings, clear the library).

import AppKit

/// A document view that starts at the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class SettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let model: AppModel
    private weak var hostWindow: NSWindow?
    private var table: NSTableView!
    private var editButton: NSButton!
    private var removeButton: NSButton!
    private var testButton: NSButton!
    private var scanButton: NSButton!
    private let scanLabel = UI.wrapping(fillsWidth: true)
    private let testLabel = UI.wrapping(fillsWidth: true)
    private let languagePopup = NSPopUpButton()
    private var editor: LibraryEditor?

    private let devicePopup = NSPopUpButton()
    private var crossfadeBox: NSButton!
    private let crossfadeSlider = NSSlider(value: 5, minValue: 1, maxValue: 10, target: nil, action: nil)
    private let crossfadeLabel = UI.label("", color: .secondaryLabelColor)
    private var normalizeBox: NSButton!
    private var speakersBox: NSButton!
    private var restoreRateBox: NSButton!
    private var resumeBox: NSButton!
    private var notifyBox: NSButton!
    private var autostartBox: NSButton!
    private var closeToTrayBox: NSButton!
    private let sliderStylePopup = NSPopUpButton()
    private let micPopup = NSPopUpButton()
    private let micLevelSlider = NSSlider(value: 20, minValue: 0, maxValue: 80, target: nil, action: nil)
    private let micLevelLabel = UI.label("")
    private let lookupPopup = NSPopUpButton()
    private let skinPopup = NSPopUpButton()
    private var micRow: NSView!

    private var bannedTable: NSTableView!
    private var restoreButton: NSButton!
    private let bannedEmpty = UI.wrapping(fillsWidth: true)
    private var banned: [BannedTrack] = []
    private var mergeTable: NSTableView!
    private var unmergeButton: NSButton!
    private let mergesEmpty = UI.wrapping(fillsWidth: true)
    private var merges: [GenreMerge] = []

    init(model: AppModel, window: NSWindow?) {
        self.model = model
        self.hostWindow = window
        super.init(frame: .zero)
        build()
        model.observe(self, [.libraries]) { [weak self] in
            self?.table.reloadData()
            self?.updateButtons()
        }
        model.observe(self, [.settings]) { [weak self] in self?.showSettings() }
        model.observe(self, [.scan]) { [weak self] in self?.showScan() }
        model.observe(self, [.banned]) { [weak self] in self?.loadBanned() }
        model.observe(self, [.genres, .cleared]) { [weak self] in self?.loadMerges() }
        showSettings()
        showScan()
        loadDevices()
        loadBanned()
        loadMerges()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }

    private func heading(_ key: String) -> NSTextField { UI.label(t(key), size: 14, bold: true) }

    /// The room above a section heading (with the stack's spacing on both sides,
    /// 24 pt), whatever the view before it: a hidden one takes its spacing along.
    private func sectionGap() -> NSView {
        let gap = NSView()
        gap.heightAnchor.constraint(equalToConstant: 8).isActive = true
        gap.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return gap
    }

    private func build() {
        // Libraries
        let note = UI.wrapping(t("libraries.note"), fillsWidth: true)
        let (scroll, table) = UI.table(columns: [("enabled", 24), ("name", 200), ("location", 260), ("tracks", 90)], flexible: "location")
        self.table = table
        table.tableColumns.first?.maxWidth = 24
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editSelected)
        scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true

        let addSmb = UI.button(t("libraries.add_smb"), self, #selector(addSmb))
        let addLocal = UI.button(t("libraries.add_local"), self, #selector(addLocal))
        editButton = UI.button(t("libraries.edit"), self, #selector(editSelected))
        removeButton = UI.button(t("libraries.remove"), self, #selector(removeSelected))
        testButton = UI.button(t("settings.test"), self, #selector(testSelected))
        scanButton = UI.button(t("settings.refresh"), self, #selector(scanPressed))
        let addRow = UI.row([addSmb, addLocal])
        let buttons = UI.row([editButton, removeButton, testButton, scanButton])

        // Playback
        devicePopup.target = self
        devicePopup.action = #selector(deviceChosen)
        devicePopup.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        devicePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let deviceRow = UI.row([UI.label(t("settings.device")), devicePopup])
        crossfadeBox = UI.checkbox(t("settings.crossfade"), self, #selector(crossfadeChanged))
        crossfadeSlider.target = self
        crossfadeSlider.action = #selector(crossfadeChanged)
        crossfadeSlider.numberOfTickMarks = 10
        crossfadeSlider.allowsTickMarkValuesOnly = true
        crossfadeSlider.toolTip = t("settings.crossfade_length")
        crossfadeSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let crossfadeRow = UI.row([crossfadeBox, crossfadeSlider, crossfadeLabel])
        normalizeBox = UI.checkbox(t("settings.normalize"), self, #selector(normalizeChanged))
        speakersBox = UI.checkbox(t("settings.fill_speakers"), self, #selector(speakersChanged))
        restoreRateBox = UI.checkbox(t("settings.restore_rate"), self, #selector(restoreRateChanged))
        resumeBox = UI.checkbox(t("settings.resume_autoplay"), self, #selector(resumeChanged))
        // The web UI's "Only these apps" is for Windows: macOS cannot tell which app it is.
        for (mode, key) in [("off", "settings.mic_off"), ("ask", "settings.mic_ask"),
                            ("lower", "settings.mic_lower"), ("pause", "settings.mic_pause")] {
            micPopup.addItem(withTitle: t(key))
            micPopup.lastItem?.representedObject = mode
        }
        micPopup.target = self
        micPopup.action = #selector(micChanged)
        micPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        micRow = UI.row([UI.label(t("settings.mic_duck")), micPopup])
        micLevelSlider.target = self
        micLevelSlider.action = #selector(micLevelMoved)
        micLevelSlider.numberOfTickMarks = 17
        micLevelSlider.allowsTickMarkValuesOnly = true
        micLevelSlider.isContinuous = true
        micLevelSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        // As wide as its longest text, so the slider stays put while it moves.
        let widest = (t("settings.mic_level", ["n": 80]) as NSString).size(withAttributes: [.font: micLevelLabel.font!])
        micLevelLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil(widest.width) + 4).isActive = true
        let micLevelRow = UI.row([micLevelLabel, micLevelSlider])

        // General
        notifyBox = UI.checkbox(t("settings.notify"), self, #selector(notifyChanged))
        autostartBox = UI.checkbox(t("settings.autostart"), self, #selector(autostartChanged))
        closeToTrayBox = UI.checkbox(t("settings.close_to_menu_bar"), self, #selector(closeToTrayChanged))
        for style in SliderStyle.allCases {
            sliderStylePopup.addItem(withTitle: t(style.labelKey))
            sliderStylePopup.lastItem?.representedObject = style.rawValue
            if style == model.sliderStyle { sliderStylePopup.select(sliderStylePopup.lastItem) }
        }
        sliderStylePopup.target = self
        sliderStylePopup.action = #selector(sliderStyleChosen)
        let sliderRow = UI.row([UI.label(t("settings.sliders")), sliderStylePopup])
        for skin in PlayerSkin.allCases {
            skinPopup.addItem(withTitle: t(skin.labelKey))
            skinPopup.lastItem?.representedObject = skin.rawValue
            if skin == model.playerSkin { skinPopup.select(skinPopup.lastItem) }
        }
        skinPopup.target = self
        skinPopup.action = #selector(skinChosen)
        let skinRow = UI.row([UI.label(t("settings.skin")), skinPopup])
        lookupPopup.target = self
        lookupPopup.action = #selector(lookupChosen)
        let lookupRow = UI.row([UI.label(t("settings.lookup_service")), lookupPopup])

        // Banned tracks
        let (bannedScroll, bannedTable) = UI.table(columns: [("track", 400)], flexible: "track")
        self.bannedTable = bannedTable
        bannedTable.allowsMultipleSelection = true
        bannedTable.dataSource = self
        bannedTable.delegate = self
        bannedScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        restoreButton = UI.button(t("settings.restore"), self, #selector(restoreSelected))
        bannedEmpty.stringValue = t("settings.no_banned")

        // Genre merges
        let mergesNote = UI.wrapping(t("settings.merges_note"), fillsWidth: true)
        let (mergeScroll, mergeTable) = UI.table(columns: [("merge", 400)], flexible: "merge")
        self.mergeTable = mergeTable
        mergeTable.allowsMultipleSelection = true
        mergeTable.dataSource = self
        mergeTable.delegate = self
        mergeScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        unmergeButton = UI.button(t("libraries.remove"), self, #selector(unmergeSelected))
        mergesEmpty.stringValue = t("settings.no_merges")

        // Language
        for code in L10n.languages {
            languagePopup.addItem(withTitle: code)
            languagePopup.lastItem?.representedObject = code
        }
        fillLanguageNames()
        languagePopup.target = self
        languagePopup.action = #selector(languageChosen)

        // Danger zone
        let dangerTitle = heading("settings.danger")
        dangerTitle.textColor = .systemRed
        let reset = UI.button(t("settings.reset"), self, #selector(resetPressed))
        let clear = UI.button(t("settings.clear"), self, #selector(clearPressed))
        let dangerRow = UI.row([reset, clear])

        let views: [NSView] = [
            heading("libraries.title"), note, scroll, addRow, buttons, scanLabel, testLabel,
            sectionGap(), heading("settings.playback"), deviceRow, crossfadeRow, normalizeBox, speakersBox, restoreRateBox,
            resumeBox, micRow, micLevelRow,
            sectionGap(), heading("settings.general"), notifyBox, autostartBox, closeToTrayBox, sliderRow, skinRow, lookupRow,
            sectionGap(), heading("settings.banned"), bannedScroll, bannedEmpty, restoreButton,
            sectionGap(), heading("settings.merges"), mergesNote, mergeScroll, mergesEmpty, unmergeButton,
            sectionGap(), heading("settings.language"), languagePopup,
            sectionGap(), dangerTitle, dangerRow,
        ]
        let column = UI.column(views)
        for view in [note, scroll, scanLabel, testLabel, bannedScroll, bannedEmpty, mergesNote, mergeScroll, mergesEmpty] as [NSView] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        for box in [crossfadeBox, normalizeBox, speakersBox, restoreRateBox, resumeBox, notifyBox, autostartBox, closeToTrayBox] {
            // Long Croatian texts wrap rather than widen the window.
            box!.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            box!.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        }

        let document = FlippedView()
        column.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12),
        ])
        let outer = NSScrollView()
        outer.drawsBackground = false
        outer.hasVerticalScroller = true
        outer.autohidesScrollers = true
        outer.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        UI.fill(self, with: outer)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: outer.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: outer.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: outer.contentView.topAnchor),
        ])
        testLabel.isHidden = true
        updateButtons()
    }

    /// Scrolls the microphone setting to the top (for screenshots).
    func scrollToMicrophone() {
        DispatchQueue.main.async {
            guard let scroll = self.subviews.first as? NSScrollView, let document = scroll.documentView else { return }
            self.layoutSubtreeIfNeeded()
            let frame = self.micRow.convert(self.micRow.bounds, to: document)
            document.scroll(NSPoint(x: 0, y: frame.minY - 8))
        }
    }

    func scrollToEnd() {
        DispatchQueue.main.async {
            guard let scroll = self.subviews.first as? NSScrollView, let document = scroll.documentView else { return }
            self.layoutSubtreeIfNeeded()
            document.scroll(NSPoint(x: 0, y: document.bounds.height))
        }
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
        testButton.isEnabled = library != nil
        restoreButton.isEnabled = !bannedTable.selectedRowIndexes.isEmpty
        unmergeButton.isEnabled = !mergeTable.selectedRowIndexes.isEmpty
    }

    private func name(_ library: LibraryInfo) -> String {
        Texts.libraryName(LibraryNaming(id: library.id, name: library.name, source: library.source), model.l10n)
    }

    // MARK: settings

    private func showSettings() {
        guard let s = model.settings else { return }
        crossfadeBox.state = s.crossfadeEnabled ? .on : .off
        crossfadeSlider.integerValue = s.crossfadeSecs
        crossfadeSlider.isEnabled = s.crossfadeEnabled
        crossfadeLabel.stringValue = t("settings.seconds", ["n": s.crossfadeSecs])
        normalizeBox.state = s.normalize ? .on : .off
        speakersBox.state = s.fillSpeakers ? .on : .off
        restoreRateBox.state = s.restoreRate != false ? .on : .off
        resumeBox.state = s.resumeAutoplay ? .on : .off
        notifyBox.state = s.notify ? .on : .off
        autostartBox.state = s.autostart ? .on : .off
        closeToTrayBox.state = s.closeToTray ? .on : .off
        selectDevice(s.device)
        let mode = s.micDuck ?? "lower"
        micPopup.select(micPopup.itemArray.first { $0.representedObject as? String == mode })
        micLevelSlider.integerValue = s.micLevel ?? 20
        // Only lowering (at once, or as an answer) uses the level.
        micLevelSlider.isEnabled = mode == "lower" || mode == "ask"
        showMicLevel()
        fillLookupServices()
    }

    private func showMicLevel() {
        micLevelLabel.stringValue = t("settings.mic_level", ["n": micLevelSlider.integerValue])
        micLevelLabel.textColor = micLevelSlider.isEnabled ? .labelColor : .disabledControlTextColor
    }

    /// The sites, then "None (a click opens nothing)".
    private func fillLookupServices() {
        lookupPopup.removeAllItems()
        let saved = model.settings?.lookupService ?? "lastfm"
        for service in model.lookupServices {
            lookupPopup.addItem(withTitle: service.name)
            lookupPopup.lastItem?.representedObject = service.id
        }
        lookupPopup.addItem(withTitle: t("settings.lookup_none"))
        lookupPopup.lastItem?.representedObject = "none"
        lookupPopup.select(lookupPopup.itemArray.first { $0.representedObject as? String == saved })
    }

    @objc private func micChanged() { saveMic() }

    @objc private func micLevelMoved() {
        showMicLevel()
        // Saved when the slider is let go.
        if NSApp.currentEvent?.type != .leftMouseDragged { saveMic() }
    }

    private func saveMic() {
        let mode = micPopup.selectedItem?.representedObject as? String ?? "lower"
        let level = UInt8(max(0, min(80, micLevelSlider.integerValue)))
        let apps = model.settings?.micApps ?? ""
        model.changeSetting { try $0.setMic(mode: mode, level: level, apps: apps) }
    }

    @objc private func lookupChosen() {
        guard let id = lookupPopup.selectedItem?.representedObject as? String else { return }
        model.changeSetting { try $0.setLookupService(service: id) }
    }

    private var deviceNames: [String] = []

    private func loadDevices() {
        model.run({ try $0.devices() }, done: { json in
            self.deviceNames = (try? JSON.decode([String].self, json)) ?? []
            self.selectDevice(self.model.settings?.device)
        })
    }

    private func selectDevice(_ saved: String?) {
        devicePopup.removeAllItems()
        for choice in Texts.deviceChoices(deviceNames, saved: saved, model.l10n) {
            devicePopup.addItem(withTitle: choice.title)
            devicePopup.lastItem?.representedObject = choice.name
            if choice.name == saved { devicePopup.select(devicePopup.lastItem) }
        }
    }

    @objc private func deviceChosen() {
        let name = devicePopup.selectedItem?.representedObject as? String
        model.changeSetting { try $0.setDevice(name: name) }
    }

    @objc private func crossfadeChanged() {
        let on = crossfadeBox.state == .on
        let secs = crossfadeSlider.integerValue
        crossfadeSlider.isEnabled = on
        crossfadeLabel.stringValue = t("settings.seconds", ["n": secs])
        model.changeSetting { try $0.setCrossfade(enabled: on, secs: UInt8(secs)) }
    }

    @objc private func normalizeChanged() {
        let on = normalizeBox.state == .on
        model.changeSetting { try $0.setNormalize(on: on) }
    }

    @objc private func speakersChanged() {
        let on = speakersBox.state == .on
        model.changeSetting { try $0.setFillSpeakers(on: on) }
    }

    @objc private func restoreRateChanged() {
        let on = restoreRateBox.state == .on
        model.changeSetting { try $0.setRestoreRate(on: on) }
    }

    // MARK: danger zone

    /// Asks, with "Also forget servers and passwords" and what each choice does.
    @objc private func resetPressed() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("settings.reset_title")
        alert.informativeText = t("settings.reset_text")
        alert.addButton(withTitle: t("settings.reset_button"))
        alert.addButton(withTitle: t("common.cancel"))
        let forget = UI.checkbox(t("settings.reset_forget"), nil, nil)
        let note = UI.wrapping(t("settings.reset_keep_servers"))
        note.preferredMaxLayoutWidth = 300
        let toggle = MenuAction { note.stringValue = self.t(forget.state == .on ? "settings.reset_forget_text" : "settings.reset_keep_servers") }
        forget.target = toggle
        forget.action = #selector(MenuAction.run)
        let box = UI.column([forget, note], spacing: 6)
        box.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
        box.translatesAutoresizingMaskIntoConstraints = true
        alert.accessoryView = box
        let answer = withExtendedLifetime(toggle) { alert.runModal() }
        guard answer == .alertFirstButtonReturn else { return }
        editor?.close()
        model.resetSettings(forgetServers: forget.state == .on)
        loadDevices()
    }

    @objc private func clearPressed() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("settings.clear_title")
        alert.informativeText = t("settings.clear_text")
        alert.addButton(withTitle: t("settings.clear_button"))
        alert.addButton(withTitle: t("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.clearLibrary()
    }

    @objc private func resumeChanged() {
        let on = resumeBox.state == .on
        model.changeSetting { try $0.setResumeAutoplay(on: on) }
    }

    @objc private func notifyChanged() {
        let on = notifyBox.state == .on
        model.changeSetting { try $0.setNotify(on: on) }
    }

    @objc private func autostartChanged() {
        let on = autostartBox.state == .on
        model.changeSetting { try $0.setAutostart(on: on) }
    }

    @objc private func closeToTrayChanged() {
        let on = closeToTrayBox.state == .on
        model.changeSetting { try $0.setCloseToTray(on: on) }
    }

    // MARK: banned tracks

    private func loadBanned() {
        model.run({ try $0.banned() }, done: { json in
            self.banned = (try? JSON.decode([BannedTrack].self, json)) ?? []
            self.bannedTable.reloadData()
            self.bannedEmpty.isHidden = !self.banned.isEmpty
            self.updateButtons()
        })
    }

    @objc private func restoreSelected() {
        let ids = bannedTable.selectedRowIndexes.compactMap { $0 < banned.count ? banned[$0].id : nil }
        guard !ids.isEmpty else { return }
        model.run({ core in
            for id in ids { try core.unban(id: id) }
        }, done: { self.model.bannedChanged() }, failed: { text in
            UI.showError(text)
            self.model.bannedChanged()
        })
    }

    // MARK: genre merges

    private func loadMerges() {
        model.run({ try $0.merges() }, done: { json in
            let merges = (try? JSON.decode([GenreMerge].self, json)) ?? []
            self.mergesEmpty.isHidden = !merges.isEmpty
            // A scan reports new genres every few seconds: the selection stays.
            guard merges != self.merges else { return }
            self.merges = merges
            self.mergeTable.reloadData()
            self.updateButtons()
        })
    }

    /// The tracks get their own genre back; the core then reports new genres.
    @objc private func unmergeSelected() {
        let chosen = mergeTable.selectedRowIndexes.compactMap { $0 < merges.count ? merges[$0] : nil }
        guard !chosen.isEmpty else { return }
        model.run({ core in
            for merge in chosen { try core.unmergeGenre(fromKey: merge.fromKey) }
        }, done: {
            self.model.toast(chosen.map { self.t("settings.merge_removed", ["from": $0.from]) }.joined(separator: "\n"))
        })
    }

    // MARK: libraries

    @objc private func addSmb() { openEditor(nil, local: false) }
    @objc private func addLocal() { openEditor(nil, local: true) }

    func addLibrary(local: Bool = false) { openEditor(nil, local: local) }

    @objc private func editSelected() {
        guard let library = selected else { return }
        if case .local = library.source {
            openEditor(library, local: true)
        } else {
            openEditor(library, local: false)
        }
    }

    private func openEditor(_ library: LibraryInfo?, local: Bool) {
        guard let window = hostWindow else { return }
        if let open = editor {
            open.bringToFront()
            return
        }
        let editor = LibraryEditor(model: model, library: library, local: local)
        self.editor = editor
        editor.present(on: window) { [weak self] in self?.editor = nil }
    }

    @objc private func removeSelected() {
        guard let library = selected, library.id != mainLibraryId else { return }
        let text = t("libraries.remove_text", ["tracks": t("libraries.tracks", ["n": library.tracks])])
        guard UI.confirm(t("libraries.remove_title", ["name": name(library)]), text,
                         ok: t("libraries.remove_button"), cancel: t("common.cancel"), window: hostWindow) else { return }
        let id = library.id
        model.run({ try $0.removeLibrary(id: id) }, done: { self.model.toast(self.t("libraries.removed")) })
    }

    @objc private func testSelected() {
        guard let library = selected else { return }
        let id = library.id
        testLabel.isHidden = false
        testLabel.stringValue = t("settings.testing")
        testLabel.textColor = .secondaryLabelColor
        testButton.isEnabled = false
        let isLocal: Bool
        if case .local = library.source { isLocal = true } else { isLocal = false }
        model.run({ core -> String in
            if case let .local(path) = library.source { return try core.testFolder(path: path) }
            return try core.testConnection(library: id, which: "primary", serverJson: nil, password: nil)
        }, done: { json in
            let status = JSON.string(json) ?? ""
            let okText = isLocal ? self.t("libraries.folder_ok") : self.t("settings.test_ok")
            self.testLabel.stringValue = "\(self.name(library)): " +
                (status == "ok" ? okText : Texts.connMessage(status, self.model.l10n))
            self.testLabel.textColor = status == "ok" ? .systemGreen : .systemRed
            self.updateButtons()
        }, failed: { text in
            self.testLabel.stringValue = text
            self.testLabel.textColor = .systemRed
            self.updateButtons()
        })
    }

    /// Refresh library, or Cancel while it runs, with the scan's progress (as in Genres).
    @objc private func scanPressed() {
        if model.scanning { model.cancelScan() } else { model.startScan() }
    }

    private func showScan() {
        scanButton.title = model.scanning ? t("common.cancel") : t("settings.refresh")
        scanLabel.stringValue = model.scanText
        scanLabel.isHidden = model.scanText.isEmpty
    }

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

    /// Settings → Sliders: this device only, every slider follows at once.
    @objc private func sliderStyleChosen() {
        guard let raw = sliderStylePopup.selectedItem?.representedObject as? String else { return }
        model.setSliderStyle(SliderStyle(stored: raw))
    }

    @objc private func skinChosen() {
        guard let raw = skinPopup.selectedItem?.representedObject as? String else { return }
        model.setPlayerSkin(PlayerSkin(stored: raw))
    }

    @objc private func languageChosen() {
        guard let code = languagePopup.selectedItem?.representedObject as? String else { return }
        model.setLanguage(code)
    }

    // MARK: tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === mergeTable { return merges.count }
        return tableView === bannedTable ? banned.count : model.libraries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === bannedTable {
            let track = banned[row]
            let view = UI.cell(tableView, "banned", Texts.bannedLabel(track))
            view.toolTip = track.relPath
            return view
        }
        if tableView === mergeTable {
            return UI.cell(tableView, "merge", "\(merges[row].from) → \(merges[row].into)")
        }
        let library = model.libraries[row]
        switch tableColumn?.identifier.rawValue {
        case "enabled":
            let box = UI.checkbox("", self, #selector(toggleEnabled(_:)))
            box.state = library.enabled ? .on : .off
            box.toolTip = t("libraries.enabled")
            return box
        case "location":
            let view = UI.cell(tableView, "location", Texts.libraryLocation(library, model.l10n), color: .secondaryLabelColor)
            view.toolTip = library.location
            return view
        case "tracks":
            return UI.cell(tableView, "tracks", t("libraries.tracks", ["n": library.tracks]),
                           color: .secondaryLabelColor, alignRight: true)
        default:
            return UI.cell(tableView, "name", name(library), color: library.enabled ? .labelColor : .secondaryLabelColor)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
        if (notification.object as? NSTableView) === table {
            testLabel.stringValue = ""
            testLabel.isHidden = true
        }
    }
}
