// The window: the player on top, Genres / Playlist / Artists / Visualization /
// Unreadable / Settings in tabs below. A language change builds the content again in the
// new language.

import AppKit

/// The window's tabs, in order.
enum Tab: Int {
    case genres, playlist, artists, visual, unreadable, settings
}

final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private var tabView: NSTabView?
    private let toastLabel = NSTextField(wrappingLabelWithString: "")
    private var toastTimer: Timer?
    /// The mini player shows instead of this window.
    private(set) var isMini = false
    private var miniPlayer: MiniPlayerController?

    init(model: AppModel, mini: Bool = false) {
        self.model = model
        isMini = mini
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "fxmp"
        window.minSize = NSSize(width: 620, height: 560)
        if Identity.keepsWindowFrames { window.setFrameAutosaveName("fxmp.main") }
        super.init(window: window)
        window.delegate = self
        if !(Identity.keepsWindowFrames && window.setFrameUsingName("fxmp.main")) { window.center() }
        build()
        model.observe(self, [.language]) { [weak self] in self?.build() }
        model.observe(self, [.toast]) { [weak self] in self?.showToast() }
        model.observe(self, [.unreadable]) { [weak self] in self?.labelUnreadable() }
        // After "Clear library" the genres show (empty), as in the web UI.
        model.observe(self, [.cleared]) { [weak self] in self?.selectTab(.genres) }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        guard let window = window else { return }
        let selected = tabView?.selectedTabViewItem.map { tabView!.indexOfTabViewItem($0) } ?? 0
        let player = PlayerView(model: model) { [weak self] in self?.setMini(true) }
        let tabs = NSTabView()
        let pages: [(String, NSView)] = [
            ("tabs.genres", GenresView(model: model)),
            ("tabs.playlist", PlaylistView(model: model)),
            ("tabs.artists", ArtistsView(model: model)),
            ("tabs.visual", VisualView(model: model)),
            ("tabs.unreadable", UnreadableView(model: model)),
            ("tabs.settings", SettingsView(model: model, window: window)),
        ]
        for (key, view) in pages {
            let item = NSTabViewItem(identifier: key)
            item.label = model.t(key)
            item.view = view
            tabs.addTabViewItem(item)
        }
        tabs.selectTabViewItem(at: min(selected, pages.count - 1))
        tabView = tabs
        labelUnreadable()

        // The player keeps its height; the tabs take the rest.
        let compact = player.heightAnchor.constraint(equalToConstant: 0)
        compact.priority = NSLayoutConstraint.Priority(260)
        compact.isActive = true
        let content = NSView()
        for view in [player, tabs] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            player.topAnchor.constraint(equalTo: content.topAnchor),
            player.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            player.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: player.bottomAnchor),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.drawsBackground = true
        toastLabel.backgroundColor = NSColor.windowBackgroundColor
        toastLabel.isBordered = true
        toastLabel.alignment = .center
        toastLabel.isHidden = true
        toastLabel.preferredMaxLayoutWidth = 520
        content.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            toastLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
        ])
        let frame = window.frame
        window.contentView = content
        window.setFrame(frame, display: true)
    }

    /// Shows fxmp's window: the mini player while it is on.
    func show() {
        if isMini {
            miniController().show(near: window)
        } else {
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func miniController() -> MiniPlayerController {
        if let mini = miniPlayer { return mini }
        let mini = MiniPlayerController(model: model) { [weak self] in self?.setMini(false) }
        miniPlayer = mini
        return mini
    }

    /// The mini player on or off (saved for the next start): one of the two
    /// windows shows, where the other was.
    func setMini(_ on: Bool) {
        guard on != isMini else { return }
        isMini = on
        model.saveMini(on)
        if on {
            miniController().show(near: window)
            window?.orderOut(nil)
        } else {
            miniPlayer?.hide()
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    func selectTab(_ tab: Tab, scrolledToEnd: Bool = false) {
        // A tab needs the full window.
        if isMini { setMini(false) }
        tabView?.selectTabViewItem(at: tab.rawValue)
        show()
        if scrolledToEnd { (tabView?.selectedTabViewItem?.view as? SettingsView)?.scrollToEnd() }
    }

    /// Cmd-F: the search field of the tab shown (a beep where there is none).
    func focusSearch() {
        func search(in view: NSView) -> NSSearchField? {
            (view as? NSSearchField) ?? view.subviews.lazy.compactMap(search(in:)).first
        }
        guard !isMini, let view = tabView?.selectedTabViewItem?.view, let field = search(in: view) else {
            NSSound.beep()
            return
        }
        show()
        window?.makeFirstResponder(field)
    }

    #if DEBUG
    /// For key tests: the tab's list gets the keys, with `row` selected.
    func focusList(row: Int) {
        func list(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap(list(in:)).first
        }
        guard let view = tabView?.selectedTabViewItem?.view, let table = list(in: view) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        window?.makeFirstResponder(table)
    }
    #endif

    /// Cmd-L: the playlist at the current track.
    func showCurrentTrack() {
        selectTab(.playlist)
        (tabView?.selectedTabViewItem?.view as? PlaylistView)?.showCurrent()
    }

    /// For screenshots: Settings scrolled to the microphone setting.
    func showSettingsMicrophone() {
        selectTab(.settings)
        (tabView?.selectedTabViewItem?.view as? SettingsView)?.scrollToMicrophone()
    }

    /// For screenshots: the now-playing menu, opened over the player (with
    /// `lookUp`: its "Look up on" sites).
    func popUpTrackMenu(lookUp: Bool) {
        guard let player = window?.contentView?.subviews.first(where: { $0 is PlayerView }) else { return }
        let menu = NSMenu()
        model.fillNowPlayingMenu(menu)
        let shown = lookUp ? (menu.items.first { $0.submenu != nil }?.submenu ?? menu) : menu
        shown.popUp(positioning: nil, at: NSPoint(x: 40, y: 40), in: player)
    }

    /// For screenshots: the Artists tab searching for `search`.
    func showArtists(search: String) {
        selectTab(.artists)
        (tabView?.selectedTabViewItem?.view as? ArtistsView)?.search(search)
    }

    /// For screenshots: the Artists tab with its first artist and album open.
    func showArtistsOpened() {
        selectTab(.artists)
        (tabView?.selectedTabViewItem?.view as? ArtistsView)?.opensFirst = true
    }

    /// For screenshots: the visualization, with `fullScreen` in its own window.
    func showVisual(fullScreen: Bool) {
        selectTab(.visual)
        if fullScreen { (tabView?.selectedTabViewItem?.view as? VisualView)?.toggleFullScreen() }
    }

    /// For screenshots: the playlist with its genre filter open, two genres ticked.
    func showPlaylistGenres() {
        selectTab(.playlist)
        (tabView?.selectedTabViewItem?.view as? PlaylistView)?.openGenreFilterForScreenshot()
    }

    /// "Unreadable (3)".
    private func labelUnreadable() {
        tabView?.tabViewItem(at: Tab.unreadable.rawValue).label = Texts.unreadableTabLabel(model.unreadableCount, model.l10n)
    }

    /// Opens the form for a new SMB library or local folder (Settings tab).
    func addLibrary(local: Bool = false) {
        selectTab(.settings)
        (tabView?.selectedTabViewItem?.view as? SettingsView)?.addLibrary(local: local)
    }

    /// The model's short message, for four seconds (ui/app.js toast).
    private func showToast() {
        toastLabel.stringValue = model.toastText
        toastLabel.isHidden = model.toastText.isEmpty
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.toastLabel.isHidden = true
        }
    }
}
