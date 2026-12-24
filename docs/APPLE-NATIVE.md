# Native Apple apps (macOS, iOS): preparation

Status: steps 1 and 2 done (the logic is in `crates/app`, callable from Swift
through `crates/apple`); step 3, the macOS app, is in `apple/macos` (player,
genres with merges, playlist with filters, moves and export, artists,
unreadable files, SMB and local-folder libraries, playback and general
settings, banned tracks, reset and clear, start at login, menu bar, media
keys, the mini player, slider styles, player looks, the microphone settings,
lookups); the iOS app is not started (decided 2026-12-22). From 0.2.0 the
native app replaces the Tauri app on macOS (decided 2026-12-24): it takes over
its bundle id, data, keychain service, log and login item (see "Identity and
data"), and CI builds its disk image; the Tauri app stays for Windows and
Android.

## Goal

A native fxmp for macOS and iOS (iPhone, iPad) that also runs on **older Macs**:
the Tauri build needs macOS 12, the native one should start on macOS 10.13 High
Sierra (the oldest the current Xcode can target), which covers Macs that Apple
stopped updating. Also the system's own media controls and less memory. The
Rust core stays the one implementation of everything that is not the screen,
so the Tauri apps (Windows, Android, Linux later) and the Apple apps play, scan
and fail over the same way.

## What we decided

Old Macs decide the toolkit:

- **Swift with AppKit (macOS) and UIKit (iOS), not SwiftUI.** SwiftUI needs macOS
  10.15 and its useful parts macOS 13; AppKit runs on 10.13. Objective-C or C
  would reach no further back and are slower to write. Swift apps for macOS
  before 10.14.4 carry the Swift runtime in the app bundle; Xcode does that.
- **Target macOS 10.13 and iOS 12.** Every API below exists there.
- **Rust stays the engine** (Rust builds run on macOS 10.12 and later, so it is
  no obstacle for old Macs). SMB, failover, scanning, tags, genres, the catalog,
  the queue, decoding and audio output already live in `crates/core` and do not
  depend on Tauri. Swift only draws and forwards what the user does.
- **One layer moves out of `src-tauri`.** Settings, libraries and their
  connection status, the playlist, the player state and the provider lookups are
  now in `src-tauri/src` and mix logic with Tauri commands and events. They move
  into a new crate `crates/app` (no Tauri dependency); `src-tauri` keeps only the
  commands, events, tray and window code that call it.
- **Swift talks to Rust through UniFFI.** `crates/app` exports an object API
  (`Player`, `Libraries`, `Catalog` …) and a callback interface for events
  (now playing, connection status, scan progress), replacing the Tauri events.
  UniFFI generates the Swift bindings; the Rust code is built as an XCFramework
  (`aarch64-apple-darwin`, `x86_64-apple-darwin`, `aarch64-apple-ios`,
  `aarch64-apple-ios-sim`).
- **Native platform services replace the plugins:**
  - passwords in the Keychain through the Security framework (the
    `CredentialStore` trait gets a Swift implementation);
  - media keys, the lock screen and Control Center through
    `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`;
  - the menu bar item through `NSStatusItem` (macOS);
  - start at login through a login-item helper and `SMLoginItemSetEnabled`
    (macOS; `SMAppService` needs macOS 13);
  - background playback through the `audio` background mode and an
    `AVAudioSession` set to playback (iOS).
- **Audio output stays in Rust (cpal over CoreAudio)** at first. If iOS
  interruptions (calls, Siri) or route changes are hard to get right through
  cpal, a Swift `AVAudioEngine` sink fed by Rust takes over on iOS only.
- **Visualization:** on Apple it is drawn natively with Metal. The Rust player
  provides the audio tap (the samples it plays) that the Tauri apps would also
  use for Butterchurn (see the ROADMAP). Real MilkDrop presets are not available
  natively: projectM uses OpenGL, which Apple has deprecated, and Butterchurn
  needs a web view. The Metal version gets its own MilkDrop-style effects.

## Order of work

1. Move the logic out of `src-tauri` into `crates/app`, with its tests; the
   Tauri app keeps working unchanged (this pays off on every platform). Done:
   `fxmp_app::App` (or the `api` functions over `Arc<AppState>`) is the whole
   app, the shell implements `fxmp_app::Host` (UI events with the Tauri event
   names and payloads, notifications, a warning box, start at login, menu
   refreshes) and passes a `Platform` (default folders, password store).
2. Add the UniFFI interface and the XCFramework build script
   (`scripts/build-apple-core.sh`); a Swift test calls into Rust. Done: see
   "The Swift interface" below.
3. macOS app (AppKit): player, genres, playlist, settings, menu bar, media
   keys, Keychain. Done, and since 0.2.0 the macOS app: see "The macOS app
   (step 3)" below.
4. iOS app: the same views in a phone layout, background playback, the lock
   screen.
5. Visualization in Metal on both. macOS done (0.2.0), see "The visualization"
   below; iOS comes with its app.
6. Distribution: a signed, notarized macOS app; TestFlight and then the App
   Store for iOS (see the ROADMAP).

## The Swift interface (step 2)

`crates/apple` (`fxmp-apple`, a static library) exports `fxmp_app::App` with
UniFFI 0.33 proc-macros. The API stays small: plain arguments cross as plain
types, and every payload crosses as a JSON string, exactly what the web UI gets
from the Tauri commands and events (Swift decodes it with `Codable`; the field
names are the Rust ones, `snake_case`).

```swift
let paths = try appIdentity(home: NSHomeDirectory(), debug: false,
                            dataDirOverride: nil, keychainOverride: nil)
let core = try FxmpCore(
    config: CoreConfig(dataDir: paths.dataDir, keychainService: paths.keychainService),
    sink: sink)                       // an EventSink
let settings = try core.settings()   // JSON Settings
try core.playGenres(keys: ["rock"])
try core.shutdown()                   // on quit: saves playlist and settings
```

- `FxmpCore(config:sink:)` starts the app; then `settings`, `saveSettings`,
  `libraries`, `saveLibrary`, `setLibraryEnabled`, `removeLibrary`,
  `testConnection`, `retryConnection`, `systemWoke`, `connectionStatus`, `genres`,
  `playGenres`, `togglePause`, `next`, `previous`, `seek`, `setVolume`,
  `nowPlaying`, `position`, `playlist`, `playlistRandomize`, `playlistRemove`,
  `startScan`, `cancelScan`, `scanStatus`, `banCurrent`, `banned`, `unban`,
  `setLanguage`, `testFolder`, `playlistAddGenres`, `playlistMove`,
  `playlistJump`, `playlistNew`, `playlistExportHint`, `playlistExport`,
  `devices`, `setDevice`, `setCrossfade`, `setNormalize`, `setFillSpeakers`,
  `setResumeAutoplay`, `setCloseToTray`, `setNotify`, `setAutostart`,
  `playlistFacets`, `playlistPlayFiltered`, `playlistAdd`,
  `playlistAddAlbum`, `playAlbum`, `artists`, `albums`, `albumTracks`,
  `knownGenres`, `mergeGenre`, `unreadable`, `unreadableCount`,
  `retryUnreadable`, `resetSettings`, `clearLibrary`, `setRestoreRate`,
  `currentSongText`, `setMini`, `setMic`, `micRespond`, `lookupServices`,
  `setLookupService`, `lookupUrl`, `currentLookupUrl`, `shutdown`. The
  microphone mode, its answer and the lookup site cross as their saved
  names (`"lower"`, `"ignore"`, `"genius"`, `"none"`). Ids are `Int64`, indexes and milliseconds
  `UInt64`; where hand-added tracks go is the enum `AddPosition` (`.next`:
  "Play next", `.end`: "Add to end").
- `appIdentity(home:debug:dataDirOverride:keychainOverride:)` (a free
  function): the app's folders and keychain service (see "Identity and data").
- `importWebLook(webkitDir:dataDir:)` (a free function, before `FxmpCore`):
  brings the Tauri app's slider style and player look over to `look.json`.
- `initLogging(logDir:)` (a free function, before `FxmpCore`): the core's log
  goes to stderr and to `fxmp.log` in that folder (`info`, the `smb` crate from
  `warn`, UTC times; rotated at 2 MB into `fxmp.old.log`).
- `EventSink` (a Swift class): `event(name:json:)` with the web UI's event
  names (`now-playing`, `connection-status`, `scan-progress`, `genres-changed`
  …), `alert(text:)`, `notify(title:body:)` and `setAutostart(enabled:)`
  (writes or removes the app's login item; returns why it failed, or `nil`).
  Called from background threads.
- Every method `throws FxmpError`: `Failed` (a message for the user),
  `InvalidArgument` (bad JSON or configuration) or `Panic` (a bug in Rust; a
  panic never crosses into Swift).
- Every method blocks: call it off the main thread.
- Start at login: `setAutostart(on:)` asks the sink first and saves the setting
  only when that worked; every `saveSettings` also passes the saved value to
  the sink, as the Tauri app does with its plugin.

**Identity and data.** `CoreConfig.dataDir` holds settings, catalog and
playlist, and passwords go to the keychain under `CoreConfig.keychainService`.
`appIdentity` gives the macOS app's: a release build uses exactly the Tauri
app's, `~/Library/Application Support/hr.pvt.fxmp` (settings, catalog,
playlist, `look.json`), `~/Library/Logs/hr.pvt.fxmp` (the log), the keychain
service `fxmp` (the same `Keychain` type, so the same accounts) and
`~/Library/LaunchAgents` for the login item; the overrides are ignored. A
debug build never touches them: `~/Library/Application Support/hr.pvt.fxmp.dev`
(or `dataDirOverride`, absolute) with the log, the login item and the WebKit
folder inside it, and the keychain service `fxmp-dev` (or `keychainOverride`);
an override naming the real folders or service is refused. The settings are
the same Rust `Settings` the Tauri app saves, and the app changes them as JSON
objects, so no field is lost (the smoke test round-trips a Tauri
`settings.json` with every field). The core refuses SMB Music Player's
keychain services and folder, and skips what only the Tauri app does at start
(`Platform::fixed_dirs`): no `SMP_DATA_DIR` override, no portable `fxmp-data`
folder and no migration from SMB Music Player (the Tauri app did that long
ago). The web UI kept the slider style and player look in WebKit's
localStorage (`fxmp.look`); `importWebLook` reads it once from a copy of
`~/Library/WebKit/hr.pvt.fxmp/WebsiteData/…/localstorage.sqlite3` into
`look.json` (never over an existing one; anything unreadable leaves the
defaults).

**Building.** `scripts/build-apple-core.sh` (needs the `aarch64-apple-darwin`
and `x86_64-apple-darwin` Rust targets and Xcode):

1. builds `fxmp-apple` in release for both with
   `MACOSX_DEPLOYMENT_TARGET=10.13`, in `target/apple-10.13` (cargo does not
   rebuild for another deployment target, so the shared `target` folder would
   hand over objects the Tauri build made for macOS 12);
2. joins them with `lipo` and checks the minimum macOS of every object
   (`otool -l`): x86_64 at most 10.13 (Rust's own standard library is built
   for 10.12), arm64 11.0, the first macOS for Apple Silicon;
3. generates the Swift bindings (`uniffi-bindgen`, the workspace crate
   `crates/uniffi-bindgen`, in library mode);
4. writes `apple/build/FxmpCore.xcframework` (the static library with
   `FxmpCoreFFI.h` and its module map) and `apple/Generated/FxmpCore.swift`.

Both outputs are generated and ignored by git: run the script after any change
to `crates/apple` or `crates/app`. An app links the XCFramework and compiles
`FxmpCore.swift` into its own module. The library is large (about 230 MB for
both architectures, unstripped objects of every dependency); the linker keeps
only what the app uses. The XCFramework has the macOS slice only; the iOS
slices (`aarch64-apple-ios`, `aarch64-apple-ios-sim`) come with step 4, when
those Rust targets are installed.

`apple/CoreSmokeTest/run.sh` builds a command-line test against the
XCFramework for arm64 (macOS 11) and x86_64 (macOS 10.13, run under Rosetta)
and runs both: a fresh temporary data folder (removed at the end), the
keychain service `fxmp-smoke-test` (nothing is written to it), the
identity (a release build's folders and service, a debug build's, the real
ones refused for a debug build), no web view look to bring over, reads of
settings, libraries, genres, connection, scan, playlist, artists, unreadable
files and the playlist's facets, a refused bad JSON and a refused SMB Music
Player service, the mini player setting saved on and off, the microphone settings
(the level capped at 80, an unknown mode refused), the lookup sites and URLs
(the default site, a chosen one, nothing to look up, switched off, an
unknown site refused), a refused and an accepted genre merge, adding unknown tracks (none
added), Play filtered with nothing left (refused), the sample-rate setting,
reset settings and clear library, and a Tauri `settings.json` with every
field read unchanged and saved back unchanged. It exits 1 on any failure.

## The macOS app (step 3)

`apple/macos` is the native macOS app: Swift 5 language mode, AppKit only (no
SwiftUI, no nibs, no Swift packages), deployment target macOS 10.13, universal
(arm64 + x86_64), bundle id `hr.pvt.fxmp` (a debug build `hr.pvt.fxmp.dev`),
ad-hoc signed with that identifier, as the Tauri app was (macOS keeps the
local network permission by it).

```sh
scripts/package-macos.sh                 # release app + apple/build/dmg/fxmp_<version>_universal.dmg
scripts/build-macos-native.sh            # core (build-apple-core.sh) + app, release
scripts/build-macos-native.sh --no-core  # app only, over the existing core build
scripts/build-macos-native.sh --debug    # a DEBUG build (see below)
```

Never open a release build for a try on a Mac with real fxmp data: it is the
installed app (its data, keychain and login item). Use a debug build.

The script runs the logic tests, compiles the sources with `swiftc` once per
architecture (`-target <arch>-apple-macosx10.13`; arm64 comes out as 11.0, the
first macOS for Apple Silicon), joins them with `lipo`, writes the bundle
(`Info.plist` with the version of `src-tauri/tauri.conf.json`,
`NSLocalNetworkUsageDescription` and the other keys of the Tauri bundle, the
icon, `ui/locales/*.json`), copies the
Swift runtime into `Contents/Frameworks` with `swift-stdlib-tool` (used only on
macOS before 10.14.4; the binary looks in `/usr/lib/swift` first), signs ad hoc
and prints the minimum macOS of each architecture. `scripts/package-macos.sh`
then packs it with `hdiutil` into a drag-to-install disk image (`fxmp.app`,
an `Applications` link, the app icon as volume icon) and checks the copy in
the image: identifier `hr.pvt.fxmp`, both architectures, minimum macOS 10.13
and 11.0, the version. CI does the same and uploads the image. There is no Xcode project:
the build is the script, and the sources are plain files. Note that
`build-apple-core.sh` empties `apple/build` first, the app included.

- `Sources/Logic`: what has no AppKit in it, ported from `ui/lib.mjs`: the JSON
  payloads (`Codable`), the translation (`L10n`: the same `ui/locales` files,
  read from the bundle at run time, the same plural rules and number grouping),
  the connection status line (`connProblem`, `connStatusText`), library names,
  scan progress and result texts, times. `apple/macos/Tests/run.sh` tests it
  against the real locale files (plain `swiftc`, no XCTest).
- `Sources/App`: `AppModel` (calls the core on a background queue, receives its
  events on the main thread, views observe topics), the window (the player on
  top; Genres, Playlist, Artists, Unreadable and Settings in tabs), the library
  form, the menu bar item and the media controls.

What it does: now playing (title, artist, album and year, genre), play/pause,
previous, next, ban (with a question), position slider with times (from the
`position` event), volume; the connection status line in the web UI's words,
with Retry when the music cannot be read; short messages ("Added 3 tracks…",
"Library saved.") at the bottom of the window for four seconds.

- Genres: in sections as in the web UI (the known genres, then under
  "Unsupported genres", a section header row that cannot be selected, the
  names from the tags and Unknown), filter, several
  selected, Play selected, Add to playlist (mixes the selected genres into
  the playing playlist without stopping it), All (every genre), double-click
  plays one; a genre's context menu adds it to the playlist or merges it into
  a known genre ("Merge into…": a search field over the genres with tracks,
  every known genre while searching; not for Unknown); refresh / cancel the
  scan, with its progress and result.
- Playlist: every entry (loaded 200 at a time as it scrolls into view), the
  current one in bold, played ones grey, filters by text, genre (several, in
  a popover with a search field and a checkbox per genre that stays open while
  genres are ticked, as the web UI's list),
  year range and unknown year, Play filtered (what the filters leave becomes
  the playlist, then the filters clear), New empty playlist (with the web UI's
  question), Randomize, Remove,
  Move up / Move down (▲ ▼), dragging an entry to another place (without a
  filter: then rows are the playlist's positions), a double-click plays an
  entry, Show current, and Export… (the web UI's question about the music
  folder, "Export only filtered" when a filter is set, then a save panel at the
  mounted music folder with `<playlist> <date>.m3u8`). A row's context menu
  copies "Artist – Title", adds it again (Play next, Add to end) or removes it.
- Artists: a search field (at most 300 artists listed, as in the web UI) over a
  tree of artists, their albums and the albums' tracks, each level read when it
  is opened and read again when the library changes (open rows stay open).
  A double-click plays an album; an album row's + (as in the web UI), its
  context menu, or "Add to playlist…" for the selection, plays an album or adds an album, a track or several tracks
  (Play next, Add to end), and copies a track's "Artist – Title".
- Unreadable (the tab shows the count): each file's path, why, how often and
  when it failed, and whether it is skipped until the next refresh; Copy all,
  Retry all, Copy path and Retry for the selection; the context menu also
  copies "Artist – Title" and adds the track to the playlist.
- Settings (one scrolling page): the libraries (on/off, add an SMB server or a
  local folder, edit, remove, test the connection or check the folder,
  refresh; an SMB library without a server reads "No server set up"); Playback
  (output device, with a saved one that is not connected still listed;
  crossfade and its length 1–10 s; normalize; stereo on all speakers; resume
  on start; restore the headset's sample rate after calls; while the
  microphone is in use: do nothing, ask, lower to the lowered volume (0–80 %)
  or pause — the web UI's "Only these apps" is left out, it is for Windows
  and the saved value is kept); General (notify when the track changes,
  start at login, closing the window keeps fxmp in the menu bar — off:
  closing quits, the slider style, the player look, the default lookup
  service with "None"); the banned tracks with Restore (several at
  once); the language; the danger zone: Reset settings to defaults (with "Also
  forget servers and passwords" and what each choice keeps) and Clear library
  (then the Genres tab shows).
- The library form has the main and an optional backup server, each with its
  own test, or for a local folder the path, Choose folder… (`NSOpenPanel`) and
  Check folder; the first library's servers are saved with `saveSettings`, the
  others with `saveLibrary`; passwords go to the keychain service
  `fxmp` through the core. A new library that is on is scanned at once.
- After sleep: five seconds after the Mac woke (`NSWorkspace.didWakeNotification`)
  the connections are checked again, so the status line is right and a dead
  connection is replaced before the next track needs it.
- Notifications: a new track shows `Artist – Title` and the year when the
  setting is on (`NSUserNotification`, the API macOS 10.13 has).
- Start at login: the LaunchAgent `~/Library/LaunchAgents/fxmp.plist` that runs
  the app with `--autostart`, read by macOS at the next login: the file the
  Tauri app's autostart plugin writes (label `fxmp`, the product name), so
  the setting carries over and there is only ever one entry.
  `SMLoginItemSetEnabled` would need a login helper app inside the bundle and
  its own signing, `SMAppService` macOS 13: a LaunchAgent works on 10.13 with
  nothing else. At start, as the Tauri app does, the setting on writes it when
  it is missing or names another program (moved since; a Tauri-written one
  for the same path is kept as it is), the setting off removes it, and the
  login item of earlier native builds (`hr.pvt.fxmp.native.plist`) is
  removed; a start at login stays in the menu bar once a library is set up.
- One fxmp: the first takes a lock on `fxmp.lock` in the data folder (its
  process id inside); a second launch on the same folder asks it to show its
  window (a distributed notification, then activating its process) and quits,
  quietly for a start at login. A release build also hands over to a running
  copy with the same bundle id (the Tauri app takes no lock).
- The app menu (About, Settings…, Hide, Hide Others, Show All, Quit), Edit,
  Player and Window menus in the app's language (`appmenu.*` keys in
  `ui/locales`, which the web UI does not use). About shows the version, the
  build (commit and date, written into `Info.plist` by the build script) and a
  link to the project page.
- Space plays or pauses in the window and the mini player (an event monitor;
  not while a text field, a button or a sheet has it). Picture and symbol
  buttons (⏮ ⏯ ⏭, ban, mini player, ▲ ▼, an album's +) carry their tooltip as
  their VoiceOver label.
- The mini player (the web UI's `btn-mini`, "Mini player (only this bar) /
  full window"): the button next to Ban track swaps the window for a small
  one with only the now-playing bar: "Artist – Title (Year)" with the genre
  chip, position and time, previous / play / next / ban, back to the full
  window, and the volume. The window is as high as the bar and only its width
  changes; it opens the first time at the full window's top left corner and
  then where it was left (`fxmp.mini`). Whether it is on is the setting `mini`
  (saved through `setMini`), so fxmp starts again as the mini player. Show
  window (menu bar item, Window menu, the Dock) shows the mini player while it
  is on; a tab from the menus (Genres, Settings…) needs the full window and
  switches back. Closing it is closing fxmp's window (keeps it in the menu
  bar, or quits). Like the web UI's, it is not kept above other windows.
- Slider styles (Settings → General → Sliders: Classic, Thin with a ring,
  Thick bar, Split bar, Pill volume; `settings.sliders*`): kept on this
  device only, as the web UI's `fxmp.look` in localStorage, in `look.json` in
  the data folder (other keys of that file are kept). The position and
  volume sliders of the player and the mini player are drawn by
  `StyledSliderCell` from the numbers of `ui/style.css`, tested in
  `Sources/Logic/SliderLook.swift`: a rounded track, filled up to the knob in
  the accent colour (the volume in amber, except Classic), the style's knob
  (white disc with a shadow, ring, a disc only while dragged, an upright bar
  in a gap, none for the pill), a soft halo on hover and while dragged, dimmed
  when disabled, colours for light and dark appearance (dark only from macOS
  10.14). The mouse follows the same geometry as the drawing; a seek happens
  when the slider is let go.
- Microphone in use: the core's watch (the default input running, the signal
  of the orange dot) lowers or pauses the music; with "Ask" the bar
  "Microphone in use" with Lower / Pause / Ignore shows in the player and
  the mini player (the `mic-ask` event) and a notification asks.
- Look up: every track menu (player, mini player, playlist, artists,
  unreadable) has "Look up on" (Last.fm, MusicBrainz, Discogs, Wikipedia,
  YouTube, Genius) and "Look up artist" on the default site; Look up current
  song is in the Player menu and the menu bar item, and a click on the
  playing title (player and mini player) does it, with the web UI's hint
  "Click to look up on …" (nothing with "None"). The core builds and checks
  the URL (only artist and title, only those sites); the app opens it with
  `NSWorkspace`.
- Player looks (Settings → General → Player look: Classic, Light, Night,
  Tonal; `settings.skin*`): on a desktop the web UI only colours the
  now-playing bar, and so does this: the bar's background and text, the
  sliders' colours, the buttons (Light's round play button, Night's dark
  ones, Tonal's text box), the mini player's chip, from the numbers of
  `ui/style.css` in `Sources/Logic/PlayerSkin.swift`; kept in `look.json`
  with the slider style (the web UI's `fxmp.look` key `skin`). Classic keeps
  the window's own look. Without `contentTintColor` (macOS 10.13) the
  picture buttons keep their system colour.
- Copy current song ("Artist – Title (Year)" on the clipboard): in the Player
  menu, the menu bar item and the player's context menu (which also bans the
  track).
- The menu bar item (the Tauri tray's ⏭ template icon, the track in its
  tooltip) works as the Tauri tray: a click is Play/Pause once the
  double-click window has passed (the system's double-click interval,
  0.25–0.4 s), a double click is Next and never also pauses
  (`TrayClicks` in `Sources/Logic/TrayMenu.swift`, ported from
  `crates/app/src/tray_click.rs`), and a right click or a Control-click opens
  the menu in the tray's order and words: the track, Pause/Resume, Previous,
  Next, Ban track (at once, without a question, as the tray), Look up current
  song, Copy current song, Genre (All, the 30 largest known genres, then the
  last selection), Volume, Output (System default, every device, a saved one
  that is not connected; read again each time the menu opens), Show window,
  Quit and the version. Volume is not the tray's list of steps but a slider
  in the menu (`VolumeMenuView`: "Volume" and the percentage over a
  `StyledSlider` in the chosen slider style; the volume follows while it is
  dragged, the menu stays open, and the menu is not rebuilt under it).
  Media keys, Control Center and the Touch Bar work through
  `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter`. The log is
  `~/Library/Logs/hr.pvt.fxmp/fxmp.log`, the Tauri app's. SIGTERM
  quits like Cmd+Q (playlist and settings saved).

### The visualization

- `VisualView.swift` is the tab, its full screen and its clock; it asks the core
  for a frame of analysis (`crates/core/src/audio/visual.rs`: waveform, 64 bands,
  bass, middle, treble and beat) for each picture, and stops when the window
  cannot be seen, another tab is open or the music is paused.
- `VisualRenderer.swift` keeps the picture of the frame before and draws the
  new one over a moved copy of it, as MilkDrop does. The eight effects are in
  `Resources/visual.metal`, compiled when the view is first shown (so that one
  source serves every macOS from 10.13). A Mac without Metal gets a message.
- `Tests/visual-frames.sh <song> <folder>` draws every effect to pictures
  without a window and prints what each costs; look at them after a change.

Not carried over from the Tauri app on macOS: the portable `fxmp-data` folder.
Not done yet: the iOS app and distribution (signing, notarization) are the
next steps (see "Order of work").
Checked only by screenshots and through the core's API so far, not by
clicking: the context menus (the track menu with "Look up on" and its sites
was opened for screenshots with `FXMP_NATIVE_SHOW`), opening a lookup in the
browser, the genre filter's popover (shown for screenshots with
`FXMP_NATIVE_SHOW=playlist-genres`), the merge dialog, the reset and clear
questions, switching the mini player on and off by its buttons, dragging the
styled sliders (their hover and pressed looks were drawn for screenshots with
`FXMP_NATIVE_SLIDER_STATE`), choosing a slider style, a player look, the
microphone mode or the lookup service in Settings, answering the microphone
bar (shown for screenshots with a made-up `mic-ask` event; a real microphone
was not used), a click on the playing title, the menu bar item's click,
double click and right click (its menu was opened for screenshots with
`FXMP_NATIVE_SHOW=tray-menu`; the click decision is unit-tested) and dragging
its volume slider, ticking genres in the playlist's genre filter, an album's
+ and Space. Not yet tried on a real
macOS 10.13 Mac.

**Data during development.** A release build uses the installed app's data
(see "Identity and data"). A DEBUG build (`--debug`) uses
`~/Library/Application Support/hr.pvt.fxmp.dev` and the keychain service
`fxmp-dev`, or the folder in `FXMP_NATIVE_DATA_DIR` (absolute) and the service
in `FXMP_NATIVE_KEYCHAIN_SERVICE` (the real ones are refused), so it can run
on a throwaway folder; it also reads `FXMP_NATIVE_SHOW` (`playlist`, `playlist-all` — plays
every genre at the saved volume first, `artists`, `artists-open` — the first
artist and album opened, `unreadable`, `settings`, `settings-end`, `editor`,
`local`, `about`, `player` — the restored track shown at 40 % and the volume
at 65 % without playing, `mini` — the same in the mini player, `mini-empty`,
`playing`, `paused`, `mini-playing`, `mini-paused` — a made-up track playing
or paused (the pause or the play symbol),
`mic` and `mini-mic` — the player or the mini player with the microphone
question open, `track-menu` and `lookup-menu` — the player's track menu or
its "Look up on" sites opened, `settings-mic` — Settings at the microphone
setting, `playlist-genres` — the playlist's genre filter open with two
genres ticked, `visual`, `visual-full`, `visual-silent` — the visualization, in
full screen, without music, `tray-menu` — the menu bar item's menu opened, in the look of
`FXMP_NATIVE_APPEARANCE`)
to open a view for a screenshot, `FXMP_NATIVE_APPEARANCE` (`light`, `dark`)
and `FXMP_NATIVE_SLIDER_STATE` (`hover`, `pressed`: every styled slider drawn
so). `FXMP_NATIVE_EDGE=1` parks the window at the screen's edge,
`FXMP_NATIVE_VISUAL=<name>` picks the effect (`tunnel`), and
`FXMP_NATIVE_KEYS="cmd+f abc return row2 delete"` types keys into the window
and logs what they did. `--profile` instead of `--debug` builds the same app
with optimized Swift, for measuring. On a throwaway data folder no window size
or place is remembered. A debug build writes its LaunchAgent into
`LaunchAgents` in its data folder, never into `~/Library/LaunchAgents`, and
reads the web view look from `WebKit` there:

```sh
open -n --env FXMP_NATIVE_DATA_DIR=/tmp/fxmp-try \
    --env FXMP_NATIVE_KEYCHAIN_SERVICE=fxmp-try apple/build/fxmp.app
```

## What is needed

- Xcode (current) and an Apple Developer Program membership for signing,
  notarization, TestFlight and the App Store.
- The Apple Rust targets: the macOS ones are installed; iOS needs
  `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`, built with
  `IPHONEOS_DEPLOYMENT_TARGET=12.0`.
- An old Intel Mac (or a macOS 10.13 virtual machine) to test the minimum.

## Open questions

- A Swift app for macOS before 10.14.4 carries the Swift runtime; the smoke
  test is a bare command-line tool and only ran on the current macOS. Whether
  the core runs on 10.13 is checked by the objects' minimum version so far;
  a real 10.13 Mac or virtual machine is still to try.
- How old is "old"? 10.13 is assumed. Going further back (10.12 and older)
  would need an older Xcode and gives up current Swift.
- Rewrite the core in Swift as well? Possible, but nothing gets older Macs
  this way; the hard part would be SMB (no maintained pure-Swift SMB2 client;
  AMSMB2 wraps the C library libsmb2, LGPL).
