// The artists: a searchable tree of artists, their albums and the albums'
// tracks, read when opened; a search also lists the songs that match. A double-click on an album or a track plays it (the
// playlist goes on after the track); the context menu (or "Add to playlist…")
// also adds an album or a track to the playlist ("Play next", "Add to end").

import AppKit

/// A row of the artist tree. Nodes are kept by name, so a reload keeps what is open.
final class ArtistNode {
    enum Kind {
        case artist(String)
        case album(artist: String, album: Album)
        case track(artist: String, AlbumTrack)
        /// A song the search found.
        case song(AlbumTrack)
        /// "…" while loading, "No albums."
        case note(String)
    }

    let kind: Kind
    /// Nil until read.
    var children: [ArtistNode]?
    /// Album nodes by name (artist) and track rows (album), reused on reload.
    var childByKey: [String: ArtistNode] = [:]

    init(_ kind: Kind) {
        self.kind = kind
    }

    /// The "…" row shown while the children are read (one per parent: an
    /// outline view needs every row to be its own object).
    lazy var placeholder = ArtistNode(.note("…"))

    var expandable: Bool {
        switch kind {
        case .artist, .album: return true
        case .track, .song, .note: return false
        }
    }
}

final class ArtistsView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    /// At most this many artists are listed (ui/app.js ARTIST_LIMIT).
    private static let limit = 300

    private let model: AppModel
    private let searchField = NSSearchField()
    private var outline: NSOutlineView!
    private var addButton: NSButton!
    private let noteLabel = UI.wrapping(fillsWidth: true)
    private var artists: [String]?
    private var shown: [ArtistNode] = []
    private var nodes: [String: ArtistNode] = [:]
    private var reloadWork: DispatchWorkItem?
    /// The songs that match the search, below the artists.
    private var songs: SongMatches?
    private var songRows: [ArtistNode] = []
    private var searchWork: DispatchWorkItem?
    /// For screenshots: open the first artist and its first album once they are read.
    var opensFirst = false

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        build()
        // A scan reports new genres every few seconds: read the artists again
        // once it has been quiet for a second.
        model.observe(self, [.genres, .cleared]) { [weak self] in self?.reloadSoon() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func t(_ key: String, _ params: [String: Any] = [:]) -> String { model.t(key, params) }

    private func build() {
        searchField.placeholderString = t("artists.search")
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addButton = UI.button(t("albums.more"), self, #selector(addPressed))

        let outline = KeyOutlineView()
        for (id, width) in [("name", 440), ("length", 70)] as [(String, CGFloat)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.width = width
            column.resizingMask = id == "name" ? .autoresizingMask : .userResizingMask
            outline.addTableColumn(column)
            if id == "name" { outline.outlineTableColumn = column }
        }
        outline.headerView = nil
        outline.usesAlternatingRowBackgroundColors = true
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        // Else opening a row widens the names and pushes the lengths and + out of the view.
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.keys.onReturn = { [weak self] in self.map { $0.activate(row: $0.outline.selectedRow) } }
        outline.allowsMultipleSelection = true
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        self.outline = outline
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let top = UI.row([searchField, addButton])
        let column = UI.column([top, scroll, noteLabel])
        for view in [top, scroll, noteLabel] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        UI.fill(self, with: column, inset: 12)
        noteLabel.isHidden = true
        updateButtons()
    }

    // MARK: loading

    private func reloadSoon() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func reload() {
        model.run({ try $0.artists() }, done: { json in
            let artists = (try? JSON.decode([String].self, json)) ?? []
            if artists != self.artists {
                self.artists = artists
                self.nodes = self.nodes.filter { artists.contains($0.key) }
                self.showArtists()
            }
            self.searchSongs()
            // The library changed: open artists and albums may have more (or fewer) rows.
            for node in self.shown where self.outline.isItemExpanded(node) { self.loadChildren(of: node) }
            if self.opensFirst, let first = self.shown.first, !self.outline.isItemExpanded(first) {
                self.outline.expandItem(first)
            }
        })
    }

    private func showArtists() {
        let all = artists ?? []
        let (names, total) = Texts.limitMatches(all, searchField.stringValue, limit: ArtistsView.limit)
        shown = names.map { name in
            if let node = nodes[name] { return node }
            let node = ArtistNode(.artist(name))
            nodes[name] = node
            return node
        } + songRows
        let open = shown.filter { outline.isItemExpanded($0) }
        outline.reloadData()
        for node in open { outline.expandItem(node) }
        reexpandAlbums(of: open)
        if all.isEmpty {
            noteLabel.stringValue = t("artists.none")
        } else if total == 0 && songRows.isEmpty {
            noteLabel.stringValue = t("artists.no_match")
        } else if total > names.count {
            noteLabel.stringValue = t("artists.truncated", ["shown": names.count, "total": total])
        } else {
            noteLabel.stringValue = ""
        }
        noteLabel.isHidden = noteLabel.stringValue.isEmpty
        updateButtons()
    }

    /// Finds the songs for the search text (two letters or more) and shows them.
    private func searchSongs() {
        let text = searchText
        guard text.count >= 2 else { return setSongs(nil) }
        model.run({ try $0.searchSongs(text: text) }, done: { json in
            // Typed on meanwhile: the next answer is the right one.
            guard text == self.searchText else { return }
            self.setSongs(try? JSON.decode(SongMatches.self, json))
        })
    }

    private var searchText: String { searchField.stringValue.trimmingCharacters(in: .whitespaces) }

    private func setSongs(_ found: SongMatches?) {
        guard found != songs else { return }
        songs = found
        songRows = []
        if let found = found, !found.songs.isEmpty {
            let shown = found.songs.count
            let heading = found.total > shown
                ? t("artists.songs_truncated", ["shown": shown, "total": found.total]) : t("artists.songs")
            songRows = [ArtistNode(.note(heading))] + found.songs.map { ArtistNode(.song($0)) }
        }
        showArtists()
    }

    /// Album rows that were open before a reload are opened again.
    private func reexpandAlbums(of artists: [ArtistNode]) {
        for artist in artists {
            for album in artist.children ?? [] where album.children != nil && openAlbums.contains(ObjectIdentifier(album)) {
                outline.expandItem(album)
            }
        }
    }

    /// Albums the user opened (kept across reloads of their artist).
    private var openAlbums = Set<ObjectIdentifier>()

    /// Reads an artist's albums or an album's tracks; rows are replaced only when
    /// they changed.
    private func loadChildren(of node: ArtistNode) {
        switch node.kind {
        case let .artist(name):
            model.run({ try $0.albums(artist: name) }, done: { json in
                let albums = (try? JSON.decode([Album].self, json)) ?? []
                let children: [ArtistNode] = albums.isEmpty ? [ArtistNode(.note(self.t("albums.none")))] : albums.map { album in
                    let key = "\(album.name)\u{0}\(album.year ?? 0)"
                    if let old = node.childByKey[key] { return old }
                    let child = ArtistNode(.album(artist: name, album: album))
                    node.childByKey[key] = child
                    return child
                }
                self.setChildren(children, of: node)
                for child in children where self.outline.isItemExpanded(child) { self.loadChildren(of: child) }
                if self.opensFirst, let first = children.first, first.expandable {
                    self.opensFirst = false
                    self.outline.expandItem(first)
                }
            })
        case let .album(artist, album):
            model.run({ try $0.albumTracks(artist: artist, album: album.name) }, done: { json in
                let tracks = (try? JSON.decode([AlbumTrack].self, json)) ?? []
                self.setChildren(tracks.map { ArtistNode(.track(artist: artist, $0)) }, of: node)
            })
        case .track, .song, .note:
            break
        }
    }

    private func setChildren(_ children: [ArtistNode], of node: ArtistNode) {
        if let old = node.children, old.count == children.count, zip(old, children).allSatisfy(same) { return }
        node.children = children
        let open = children.filter { openAlbums.contains(ObjectIdentifier($0)) }
        outline.reloadItem(node, reloadChildren: true)
        for child in open where child.children != nil { outline.expandItem(child) }
        updateButtons()
    }

    private func same(_ a: ArtistNode, _ b: ArtistNode) -> Bool {
        switch (a.kind, b.kind) {
        case let (.track(_, x), .track(_, y)): return x == y
        case let (.note(x), .note(y)): return x == y
        default: return a === b
        }
    }

    // MARK: outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? ArtistNode else { return shown.count }
        // A placeholder while the rows are read, so the row can open at once.
        return node.children?.count ?? 1
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? ArtistNode else { return shown[index] }
        return node.children?[index] ?? node.placeholder
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ArtistNode)?.expandable ?? false
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ArtistNode else { return }
        if case .album = node.kind { openAlbums.insert(ObjectIdentifier(node)) }
        // Read again on every open (the library may have changed).
        loadChildren(of: node)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ArtistNode else { return }
        openAlbums.remove(ObjectIdentifier(node))
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ArtistNode else { return nil }
        let isLength = tableColumn?.identifier.rawValue == "length"
        switch node.kind {
        case let .artist(name):
            if isLength { return UI.cell(outlineView, "length", "") }
            let view = UI.cell(outlineView, "name", name.isEmpty ? t("artists.unknown") : name, bold: true)
            view.toolTip = name
            return view
        case let .album(_, album):
            if isLength { return albumAddButton(outlineView) }
            let view = UI.cell(outlineView, "name", Texts.albumLabel(album, model.l10n))
            view.toolTip = t("albums.play")
            return view
        case let .track(artist, track):
            if isLength {
                return UI.cell(outlineView, "length", track.durationMs.map { Texts.formatTime($0) } ?? "",
                               color: .secondaryLabelColor, alignRight: true)
            }
            let view = UI.cell(outlineView, "name", Texts.albumTrackLabel(track, artist: artist))
            view.toolTip = Texts.trackLabel(artist: track.artist, title: track.title, year: track.year)
            return view
        case let .song(track):
            if isLength {
                return UI.cell(outlineView, "length", track.durationMs.map { Texts.formatTime($0) } ?? "",
                               color: .secondaryLabelColor, alignRight: true)
            }
            let view = UI.cell(outlineView, "name", Texts.trackLabel(artist: track.artist, title: track.title, year: track.year))
            view.toolTip = view.textField?.stringValue
            return view
        case let .note(text):
            return UI.cell(outlineView, isLength ? "length" : "name", isLength ? "" : text, color: .secondaryLabelColor)
        }
    }

    /// The album row's "+" (ui/app.js albumsWrap): the album's menu at the button.
    private func albumAddButton(_ outlineView: NSOutlineView) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("album.add")
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: nil) { return reused }
        let holder = NSView()
        holder.identifier = identifier
        let button = NSButton(image: NSImage(named: NSImage.addTemplateName) ?? NSImage(),
                              target: self, action: #selector(albumAddPressed(_:)))
        button.bezelStyle = .roundRect
        button.imagePosition = .imageOnly
        button.toolTip = t("albums.more")
        button.setAccessibilityLabel(t("albums.more"))
        button.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -4),
            button.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])
        return holder
    }

    @objc private func albumAddPressed(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, let node = outline.item(atRow: row) as? ArtistNode,
              case let .album(artist, album) = node.kind else { return }
        let menu = NSMenu()
        for item in model.albumMenuItems(artist: artist, album: album.name) { menu.addItem(item) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    // MARK: actions

    @objc private func searchChanged() {
        showArtists()
        searchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.searchSongs() }
        searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// For screenshots: a search for `text`.
    func search(_ text: String) {
        searchField.stringValue = text
        searchChanged()
    }

    private var selectedNodes: [ArtistNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ArtistNode }
    }

    private func updateButtons() {
        addButton.isEnabled = !menuItems(for: selectedNodes).isEmpty
    }

    /// An album or a track plays; an artist opens or closes.
    @objc private func doubleClicked() { activate(row: outline.clickedRow) }

    private func activate(row: Int) {
        guard row >= 0, let node = outline.item(atRow: row) as? ArtistNode else { return }
        switch node.kind {
        case let .album(artist, album):
            model.playAlbum(artist: artist, album: album.name)
        case .artist:
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        case let .track(_, track), let .song(track):
            model.playTrack(track.id)
        case .note:
            break
        }
    }

    @objc private func addPressed() {
        let menu = NSMenu()
        for item in menuItems(for: selectedNodes) { menu.addItem(item) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: addButton.bounds.height + 4), in: addButton)
    }

    /// The menu for `nodes`: an album's, or for tracks copy (one) and adding them.
    private func menuItems(for nodes: [ArtistNode]) -> [NSMenuItem] {
        let tracks: [AlbumTrack] = nodes.compactMap { node in
            switch node.kind {
            case let .track(_, track), let .song(track): return track
            default: return nil
            }
        }
        if nodes.count == 1, case let .album(artist, album) = nodes[0].kind {
            return model.albumMenuItems(artist: artist, album: album.name)
        }
        if tracks.count == 1 && nodes.count == 1 {
            let track = tracks[0]
            return model.trackMenuItems(artist: track.artist, title: track.title, year: track.year, id: track.id, play: true)
        }
        guard tracks.count > 1 else { return [] }
        let ids = tracks.map { $0.id }
        return [
            UI.menuItem(t("menu.play_next")) { [weak self] in self?.model.addToPlaylist(ids, at: .next) },
            UI.menuItem(t("menu.add_to_end")) { [weak self] in self?.model.addToPlaylist(ids, at: .end) },
        ]
    }

    /// The context menu: for the clicked row, or the selection when it holds it.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let clicked = outline.item(atRow: row) as? ArtistNode else { return }
        let nodes = outline.selectedRowIndexes.contains(row) ? selectedNodes : [clicked]
        for item in menuItems(for: nodes) { menu.addItem(item) }
    }
}
