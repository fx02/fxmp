// The app's state on the main thread: FxmpCore's calls run on a background
// queue, its events arrive here and the views observe the topics they show.

import AppKit

/// Receives the core's events on its threads and hands them to the main thread.
final class Sink: EventSink, @unchecked Sendable {
    /// Set once the model exists; events that come earlier wait on the main queue.
    weak var model: AppModel?

    func event(name: String, json: String) {
        DispatchQueue.main.async { self.model?.handle(event: name, json: json) }
    }

    func alert(text: String) {
        DispatchQueue.main.async { UI.showError(text) }
    }

    func notify(title: String, body: String) {
        DispatchQueue.main.async { Sink.deliver(title: title, body: body) }
    }

    /// The core's settings save asks for this; it writes or removes the LaunchAgent.
    func setAutostart(enabled: Bool) -> String? {
        guard let executable = Identity.executable else { return "no executable path" }
        do {
            try LoginItem.set(enabled, executable: executable, agentsFolder: Identity.launchAgentsFolder)
            NSLog("fxmp: start at login %@", enabled ? "on" : "off")
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func deliver(title: String, body: String) {
        let note = NSUserNotification()
        note.title = title
        note.informativeText = body
        NSUserNotificationCenter.default.deliver(note)
    }
}

enum Topic {
    case nowPlaying, position, status, libraries, genres, playlist, scan, volume, language, settings, banned, toast
    /// The unreadable files (and their count) changed.
    case unreadable
    /// The library was cleared.
    case cleared
    /// The slider style or the player skin changed.
    case look
    /// The "Microphone in use" question opened or closed.
    case mic
    /// The output device went to a call's sample rate or back.
    case callQuality
}

final class AppModel {
    let core: FxmpCore
    private let queue = DispatchQueue(label: "hr.pvt.fxmp.core", qos: .userInitiated, attributes: .concurrent)
    private let localesFolder: URL
    /// Where this device's look (`look.json`) is kept: the data folder.
    private let lookFolder: URL
    /// Settings → Sliders (this device only).
    private(set) var sliderStyle: SliderStyle
    /// Settings → Player look (this device only).
    private(set) var playerSkin: PlayerSkin
    /// The visualization's effect and how it changes (this device only).
    var visual: VisualSettings {
        didSet {
            guard visual != oldValue else { return }
            do { try LookStore.setVisual(visual, in: lookFolder) } catch { NSLog("fxmp: %@", error.localizedDescription) }
        }
    }

    private(set) var l10n: L10n
    private(set) var nowPlaying: NowPlaying?
    private(set) var position: PositionPayload?
    private(set) var status: StatusPayload?
    private(set) var libraries: [LibraryInfo] = []
    private(set) var volume: Float = 1
    private(set) var scanning = false
    /// The scan's progress, or how the last scan ended.
    private(set) var scanText = ""
    private(set) var settings: AppSettings?
    /// A short message for the user (shown for a few seconds).
    private(set) var toastText = ""
    private var notifiedTrack: Int64?
    /// How many files cannot be read (the Unreadable tab's count).
    private(set) var unreadableCount = 0
    private var unreadableReload: DispatchWorkItem?
    /// The lookup sites, in menu order ("Look up on").
    private(set) var lookupServices: [LookupService] = []
    /// The "Microphone in use" question is open (the bar with Lower / Pause / Ignore).
    private(set) var micAsking = false
    private(set) var callQuality: CallQuality?

    private struct Observer {
        weak var owner: AnyObject?
        let topics: [Topic]
        let callback: () -> Void
    }
    private var observers: [Observer] = []

    init(core: FxmpCore, localesFolder: URL, lookFolder: URL, language: String, volume: Float) {
        self.core = core
        self.localesFolder = localesFolder
        self.lookFolder = lookFolder
        self.sliderStyle = LookStore.sliders(in: lookFolder)
        self.playerSkin = LookStore.skin(in: lookFolder)
        self.visual = LookStore.visual(in: lookFolder)
        self.l10n = L10n(lang: L10n.languages.contains(language) ? language : "en", folder: localesFolder)
        self.volume = volume
    }

    func t(_ key: String, _ params: [String: Any] = [:]) -> String { l10n.t(key, params) }

    /// Calls `callback` on the main thread when one of `topics` changes, as long
    /// as `owner` lives.
    func observe(_ owner: AnyObject, _ topics: [Topic], _ callback: @escaping () -> Void) {
        observers.append(Observer(owner: owner, topics: topics, callback: callback))
    }

    private func changed(_ topic: Topic) {
        observers.removeAll { $0.owner == nil }
        for observer in observers where observer.topics.contains(topic) {
            observer.callback()
        }
    }

    // MARK: calls

    /// Runs `work` off the main thread; `done` gets its result on the main thread.
    /// A failure is shown to the user unless `failed` takes it.
    func run<T>(_ work: @escaping (FxmpCore) throws -> T,
                done: @escaping (T) -> Void = { _ in },
                failed: ((String) -> Void)? = nil) {
        let core = self.core
        queue.async {
            do {
                let value = try work(core)
                DispatchQueue.main.async { done(value) }
            } catch {
                let text = AppModel.message(error)
                NSLog("fxmp: %@", text)
                DispatchQueue.main.async {
                    if let failed = failed { failed(text) } else { UI.showError(text) }
                }
            }
        }
    }

    static func message(_ error: Error) -> String {
        if let error = error as? FxmpError {
            switch error {
            case let .Failed(message), let .InvalidArgument(message), let .Panic(message):
                return message
            }
        }
        return error.localizedDescription
    }

    /// Loads what the views show at start.
    func loadInitial() {
        run({ try $0.nowPlaying() }, done: { self.setNowPlaying($0) })
        run({ try $0.connectionStatus() }, done: { self.setStatus($0) })
        run({ try $0.callQuality() }, done: { self.setCallQuality($0) })
        run({ try $0.scanStatus() }, done: { json in
            if let scan = JSON.optional(ScanStatus.self, json), scan.scanning {
                self.scanning = true
                self.scanText = Texts.scanProgressText(scan.progress, self.l10n)
                self.changed(.scan)
            }
        })
        reloadLibraries()
        reloadSettings()
        reloadUnreadableCount()
        run({ try $0.lookupServices() }, done: { json in
            self.lookupServices = (try? JSON.decode([LookupService].self, json)) ?? []
            // Settings and the player name the default site.
            self.changed(.settings)
            self.changed(.nowPlaying)
        })
    }

    func reloadUnreadableCount() {
        run({ try $0.unreadableCount() }, done: { count in
            self.unreadableCount = Int(count)
            self.changed(.unreadable)
        }, failed: { text in NSLog("fxmp: %@", text) })
    }

    /// Shows `settings` (the core's JSON `Settings`) as the saved settings.
    func setSettings(_ json: String) {
        guard let settings = try? JSON.decode(AppSettings.self, json) else { return }
        self.settings = settings
        changed(.settings)
    }

    func reloadSettings() {
        run({ try $0.settings() }, done: { json in
            guard let settings = try? JSON.decode(AppSettings.self, json) else { return }
            self.settings = settings
            self.changed(.settings)
        })
    }

    /// Runs a settings change, then shows the saved settings (also after a
    /// failure, so a switch the core refused flips back).
    func changeSetting(_ work: @escaping (FxmpCore) throws -> Void) {
        run(work, done: { self.reloadSettings() }, failed: { text in
            UI.showError(text)
            self.reloadSettings()
        })
    }

    func toast(_ text: String) {
        toastText = text
        changed(.toast)
    }

    /// Tells the views the banned list (and with it the genre counts) changed.
    func bannedChanged() {
        changed(.banned)
        changed(.genres)
    }

    /// Nothing plays because the music is still being reached.
    var connecting: Bool { nowPlaying == nil && hasServer && Texts.isConnecting(status) }

    /// Whether any library has somewhere to read from (the first one may have
    /// no server yet).
    var hasServer: Bool {
        libraries.contains { library in
            if case let .smb(primary, _) = library.source {
                return !primary.host.trimmingCharacters(in: .whitespaces).isEmpty
            }
            return true
        }
    }

    func reloadLibraries() {
        run({ try $0.libraries() }, done: { json in
            self.libraries = (try? JSON.decode([LibraryInfo].self, json)) ?? []
            self.changed(.libraries)
            // The status line names libraries from this list.
            self.changed(.status)
        })
    }

    func togglePause() { run({ try $0.togglePause() }) }
    func next() { run({ try $0.next() }) }
    func previous() { run({ try $0.previous() }) }
    func seek(_ ms: UInt64) { run({ try $0.seek(ms: ms) }) }
    func retry() { run({ try $0.retryConnection() }) }
    /// The Mac woke from sleep: the connections are checked again.
    func systemWoke() { run({ try $0.systemWoke() }) }
    func startScan() { run({ try $0.startScan() }) }
    func cancelScan() { run({ try $0.cancelScan() }) }

    func banCurrent() {
        guard let np = nowPlaying else { return }
        let track = Texts.trackLabel(artist: np.artist, title: np.title, year: np.year)
        guard UI.confirm(t("menu.ban_title", ["track": track]), t("menu.ban_text"),
                         ok: t("menu.ban"), cancel: t("common.cancel"), window: nil) else { return }
        ban(track)
    }

    /// Bans the playing track without a question (the menu bar item's Ban track,
    /// as the Tauri tray); a notification tells which one, as the window may be closed.
    func banCurrentNow() {
        guard let np = nowPlaying else { return }
        let track = Texts.trackLabel(artist: np.artist, title: np.title, year: np.year)
        ban(track) { Sink.deliver(title: self.t("player.banned", ["track": track]), body: "") }
    }

    private func ban(_ track: String, done: @escaping () -> Void = {}) {
        run({ try $0.banCurrent() }, done: {
            self.bannedChanged()
            self.toast(self.t("player.banned", ["track": track]))
            done()
        })
    }

    /// Runs `play`, which replaces the playlist; asks first when tracks added by
    /// hand would go.
    func replacingPlaylist(_ play: @escaping () -> Void) {
        run({ try $0.playlistAsksReplace() }, done: { asks in
            if asks {
                // From the menu bar another app may be in front.
                NSApp.activate(ignoringOtherApps: true)
                guard UI.confirm(self.t("playlist.replace_title"), self.t("playlist.replace_text"),
                                 ok: self.t("playlist.replace_button"), cancel: self.t("common.cancel"),
                                 window: nil) else { return }
            }
            play()
        })
    }

    /// Plays the genres `keys` (every genre when empty); the saved last
    /// selection follows.
    func playGenres(_ keys: [String]) {
        replacingPlaylist {
            self.run({ try $0.playGenres(keys: keys) }, done: { self.reloadSettings() })
        }
    }

    // MARK: tracks by hand

    /// "Artist – Title (Year)" on the clipboard, with a short message.
    func copyTrack(artist: String, title: String, year: Int?) {
        copySong(Texts.trackLabel(artist: artist, title: title, year: year))
    }

    private func copySong(_ text: String) {
        toast(UI.copy(text) ? t("menu.copied", ["text": text]) : t("unreadable.copy_failed"))
    }

    /// "Copy current song" (the tray's and the player's).
    func copyCurrentSong() {
        run({ try $0.currentSongText() }, done: { text in
            if let text = text { self.copySong(text) } else { self.toast(self.t("err.nothing_playing")) }
        })
    }

    /// "Play next" / "Add to end" for tracks; tells how many were added.
    func addToPlaylist(_ ids: [Int64], at: AddPosition) {
        run({ try $0.playlistAdd(ids: ids, at: at) }, done: { added in
            self.toast(self.t("playlist.added", ["n": Int(added)]))
        })
    }

    /// "Play next" / "Add to end" for an album.
    func addAlbum(artist: String, album: String, at: AddPosition) {
        run({ try $0.playlistAddAlbum(artist: artist, album: album, at: at) }, done: { added in
            self.toast(self.t("playlist.added", ["n": Int(added)]))
        })
    }

    func playAlbum(artist: String, album: String) {
        replacingPlaylist { self.run({ try $0.playAlbum(artist: artist, album: album) }) }
    }

    /// Plays a track of the library now; the playlist goes on after it.
    func playTrack(_ id: Int64) { run({ try $0.playTrack(id: id) }) }

    // MARK: looking up

    /// Opens the search for `artist` and `title` (the artist alone without a
    /// title) on `service` (the default one when nil); nothing when looking up
    /// is switched off.
    func lookUp(service: String?, artist: String, title: String?) {
        run({ try $0.lookupUrl(service: service, artist: artist, title: title) }, done: { self.open($0) })
    }

    /// "Look up current song" on the default service.
    func lookUpCurrentSong() {
        guard nowPlaying != nil else {
            toast(t("err.nothing_playing"))
            return
        }
        run({ try $0.currentLookupUrl() }, done: { self.open($0) }, failed: { self.toast($0) })
    }

    /// Looking up is switched off in Settings ("None").
    var lookupOff: Bool { settings?.lookupService == "none" }

    /// The default site's name, for "Click to look up on …".
    var lookupServiceName: String {
        let id = settings?.lookupService
        return (lookupServices.first { $0.id == id } ?? lookupServices.first)?.name ?? ""
    }

    private func open(_ url: String?) {
        guard let url = url else { return }
        guard let link = URL(string: url), NSWorkspace.shared.open(link) else {
            toast(t("err.open_browser", ["error": url]))
            return
        }
    }

    /// "Look up on" (a submenu of the sites) and "Look up artist".
    private func lookupItems(artist: String, title: String) -> [NSMenuItem] {
        let sites = NSMenu()
        for service in lookupServices {
            let id = service.id
            sites.addItem(UI.menuItem(service.name) { [weak self] in self?.lookUp(service: id, artist: artist, title: title) })
        }
        let on = NSMenuItem(title: t("menu.lookup_on"), action: nil, keyEquivalent: "")
        on.submenu = sites
        var items = [on]
        if !artist.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(UI.menuItem(t("menu.lookup_artist")) { [weak self] in self?.lookUp(service: nil, artist: artist, title: nil) })
        }
        return items
    }

    /// The menu of a track: copy, look up, then (with an id) Play next and Add
    /// to end (ui/app.js trackMenu); with `play` Play at the top.
    func trackMenuItems(artist: String, title: String, year: Int?, id: Int64?, play: Bool = false) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if play, let id = id {
            items += [UI.menuItem(t("menu.play_track")) { [weak self] in self?.playTrack(id) }, .separator()]
        }
        items += [UI.menuItem(t("menu.copy_song")) { [weak self] in
            self?.copyTrack(artist: artist, title: title, year: year)
        }]
        items += lookupItems(artist: artist, title: title)
        if let id = id {
            items.append(.separator())
            items.append(UI.menuItem(t("menu.play_next")) { [weak self] in self?.addToPlaylist([id], at: .next) })
            items.append(UI.menuItem(t("menu.add_to_end")) { [weak self] in self?.addToPlaylist([id], at: .end) })
        }
        return items
    }

    /// The now-playing menu of the player and the mini player: copy the song,
    /// look it up, Never play again (ui/app.js nowPlayingMenu).
    func fillNowPlayingMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let np = nowPlaying else { return }
        for item in trackMenuItems(artist: np.artist, title: np.title, year: np.year, id: nil) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(UI.menuItem(t("menu.ban")) { [weak self] in self?.banCurrent() })
    }

    /// The menu of an album (ui/app.js albumMenu).
    func albumMenuItems(artist: String, album: String) -> [NSMenuItem] {
        [
            UI.menuItem(t("menu.play_album")) { [weak self] in self?.playAlbum(artist: artist, album: album) },
            .separator(),
            UI.menuItem(t("menu.play_next")) { [weak self] in self?.addAlbum(artist: artist, album: album, at: .next) },
            UI.menuItem(t("menu.add_to_end")) { [weak self] in self?.addAlbum(artist: artist, album: album, at: .end) },
        ]
    }

    // MARK: danger zone

    /// "Reset settings to defaults"; with `forgetServers` also the servers and
    /// their passwords.
    func resetSettings(forgetServers: Bool) {
        run({ try $0.resetSettings(forgetServers: forgetServers) }, done: { json in
            self.setSettings(json)
            self.afterReset()
            self.toast(self.t("settings.reset_done"))
        }, failed: { text in
            // Part of it may have happened (passwords deleted): show what is saved now.
            UI.showError(text)
            self.reloadSettings()
            self.afterReset()
        })
    }

    private func afterReset() {
        reloadLibraries()
        changed(.genres)
    }

    /// "Clear library".
    func clearLibrary() {
        run({ try $0.clearLibrary() }, done: {
            self.reloadLibraries()
            self.reloadSettings()
            self.bannedChanged()
            self.reloadUnreadableCount()
            self.changed(.cleared)
            self.toast(self.t("settings.clear_done"))
        })
    }

    func setVolume(_ value: Float) {
        volume = value
        run({ try $0.setVolume(volume: value) })
    }

    /// Settings → Sliders: kept on this device, shown at once by every slider.
    func setSliderStyle(_ style: SliderStyle) {
        guard style != sliderStyle else { return }
        sliderStyle = style
        do {
            try LookStore.setSliders(style, in: lookFolder)
        } catch {
            // Not kept: the style still shows until the app quits.
            NSLog("fxmp: slider style not saved: %@", error.localizedDescription)
        }
        changed(.look)
    }

    // MARK: microphone

    /// The answer to "Microphone in use": `lower`, `pause` or `ignore`.
    func micRespond(_ answer: String) {
        micAsking = false
        changed(.mic)
        run({ try $0.micRespond(answer: answer) })
    }

    /// Settings → Player look: kept on this device, shown at once by the bar.
    func setPlayerSkin(_ skin: PlayerSkin) {
        guard skin != playerSkin else { return }
        playerSkin = skin
        do {
            try LookStore.setSkin(skin, in: lookFolder)
        } catch {
            NSLog("fxmp: player look not saved: %@", error.localizedDescription)
        }
        changed(.look)
    }

    /// The mini player on or off, saved for the next start.
    func saveMini(_ on: Bool) {
        run({ try $0.setMini(on: on) }, failed: { text in NSLog("fxmp: %@", text) })
    }

    func setLanguage(_ lang: String) {
        guard lang != l10n.lang else { return }
        run({ try $0.setLanguage(lang: lang) }, done: {
            self.l10n = L10n(lang: lang, folder: self.localesFolder)
            self.changed(.language)
        })
    }

    // MARK: events

    func handle(event name: String, json: String) {
        switch name {
        case "now-playing":
            setNowPlaying(json)
        case "position":
            position = JSON.optional(PositionPayload.self, json)
            changed(.position)
        case "connection-status":
            setStatus(json)
        case "scan-progress":
            scanning = true
            scanText = Texts.scanProgressText(JSON.optional(ScanProgress.self, json), l10n)
            changed(.scan)
        case "scan-done":
            scanning = false
            scanText = JSON.optional(ScanDone.self, json).map { Texts.scanDoneText($0, l10n) } ?? ""
            changed(.scan)
            reloadLibraries()
        case "genres-changed":
            changed(.genres)
        case "playlist-changed":
            changed(.playlist)
        case "unreadable-changed":
            // Comes in bursts while a scan or the player fails files.
            unreadableReload?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reloadUnreadableCount() }
            unreadableReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        case "mic-ask":
            micAsking = json.trimmingCharacters(in: .whitespaces) == "true"
            changed(.mic)
        case "call-quality":
            setCallQuality(json)
        case "libraries-changed":
            reloadLibraries()
        case "audio-changed":
            if let audio = JSON.optional(AudioPayload.self, json) {
                volume = audio.volume
                changed(.volume)
                // The device list follows the tray; a volume change alone needs no reload.
                if let settings = settings, settings.device != audio.device { reloadSettings() }
            }
        default:
            break
        }
    }

    private func setCallQuality(_ json: String) {
        callQuality = JSON.optional(CallQuality.self, json)
        changed(.callQuality)
    }

    private func setNowPlaying(_ json: String) {
        nowPlaying = JSON.optional(NowPlaying.self, json)
        if position?.id != nowPlaying?.id { position = nil }
        notifyNewTrack()
        changed(.nowPlaying)
        changed(.playlist)
    }

    /// The track notification, once per new track, when the setting is on.
    private func notifyNewTrack() {
        let id = nowPlaying?.id
        guard id != notifiedTrack else { return }
        notifiedTrack = id
        guard let np = nowPlaying, settings?.notify == true else { return }
        let text = Texts.notificationText(np)
        Sink.deliver(title: text.title, body: text.body)
    }

    private func setStatus(_ json: String) {
        status = JSON.optional(StatusPayload.self, json)
        changed(.status)
    }
}
