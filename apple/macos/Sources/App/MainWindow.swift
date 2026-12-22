// The window: the player on top, Genres / Playlist / Settings in tabs below.
// A language change builds the content again in the new language.

import AppKit

final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private var tabView: NSTabView?

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "fxmp"
        window.minSize = NSSize(width: 620, height: 560)
        window.setFrameAutosaveName("fxmp.main")
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName("fxmp.main") { window.center() }
        build()
        model.observe(self, [.language]) { [weak self] in self?.build() }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func build() {
        guard let window = window else { return }
        let selected = tabView?.selectedTabViewItem.map { tabView!.indexOfTabViewItem($0) } ?? 0
        let player = PlayerView(model: model)
        let tabs = NSTabView()
        let pages: [(String, NSView)] = [
            ("tabs.genres", GenresView(model: model)),
            ("tabs.playlist", PlaylistView(model: model)),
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
        let frame = window.frame
        window.contentView = content
        window.setFrame(frame, display: true)
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectTab(_ index: Int) {
        tabView?.selectTabViewItem(at: index)
        show()
    }

    /// Opens the form for a new SMB library (Settings tab).
    func addLibrary() {
        selectTab(2)
        (tabView?.selectedTabViewItem?.view as? SettingsView)?.addLibrary()
    }
}
