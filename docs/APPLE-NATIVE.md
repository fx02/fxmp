# Native Apple apps (macOS, iOS): preparation

Status: steps 1 and 2 done (the logic is in `crates/app`, callable from Swift
through `crates/apple`); step 3, the macOS app, is in `apple/macos` (player,
genres with merges, playlist with filters, moves and export, artists,
unreadable files, SMB and local-folder libraries, playback and general
settings, banned tracks, reset and clear, start at login, menu bar, media
keys, the mini player, slider styles, player looks, the microphone settings,
lookups); the iOS app is not started (decided 2026-12-22).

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
   keys, Keychain. Run it next to the Tauri build until it does everything that
   one does. Started: see "The macOS app (step 3)" below.
4. iOS app: the same views in a phone layout, background playback, the lock
   screen.
5. Visualization in Metal on both.
6. Distribution: a signed, notarized macOS app; TestFlight and then the App
   Store for iOS (see the ROADMAP).

## The Swift interface (step 2)

`crates/apple` (`fxmp-apple`, a static library) exports `fxmp_app::App` with
UniFFI 0.33 proc-macros. The API stays small: plain arguments cross as plain
types, and every payload crosses as a JSON string, exactly what the web UI gets
from the Tauri commands and events (Swift decodes it with `Codable`; the field
names are the Rust ones, `snake_case`).

```swift
let core = try FxmpCore(
    config: CoreConfig(dataDir: folder.path, keychainService: "fxmp-native"),
    sink: sink)                       // an EventSink
let settings = try core.settings()   // JSON Settings
try core.playGenres(keys: ["rock"])
try core.shutdown()                   // on quit: saves playlist and settings
```

- `FxmpCore(config:sink:)` starts the app; then `settings`, `saveSettings`,
  `libraries`, `saveLibrary`, `setLibraryEnabled`, `removeLibrary`,
  `testConnection`, `retryConnection`, `connectionStatus`, `genres`,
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

**Data and passwords during development.** The native app never shares the
Tauri app's data: `CoreConfig.dataDir` holds settings, catalog and playlist,
and passwords go to the keychain under `CoreConfig.keychainService`. The core
refuses the Tauri app's services (`fxmp`, `fxmp-dev`), SMB Music Player's, and
the folders `hr.pvt.fxmp` and `hr.pvt.smb-music-player`. It also skips what
only the Tauri app does at start (`Platform::fixed_dirs`): no `SMP_DATA_DIR`
override, no portable `fxmp-data` folder and no migration from SMB Music
Player.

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
keychain service `fxmp-native-test` (nothing is written to it), reads of
settings, libraries, genres, connection, scan, playlist, artists, unreadable
files and the playlist's facets, a refused bad JSON and a refused `fxmp`
service, the mini player setting saved on and off, the microphone settings
(the level capped at 80, an unknown mode refused), the lookup sites and URLs
(the default site, a chosen one, nothing to look up, switched off, an
unknown site refused), a refused and an accepted genre merge, adding unknown tracks (none
added), Play filtered with nothing left (refused), the sample-rate setting,
reset settings and clear library. It exits 1 on any failure.

## The macOS app (step 3)

`apple/macos` is the native macOS app: Swift 5 language mode, AppKit only (no
SwiftUI, no nibs, no Swift packages), deployment target macOS 10.13, universal
(arm64 + x86_64), bundle id `hr.pvt.fxmp.native`, ad-hoc signed.

```sh
scripts/build-macos-native.sh            # core (build-apple-core.sh) + app, release
scripts/build-macos-native.sh --no-core  # app only, over the existing core build
scripts/build-macos-native.sh --debug    # a DEBUG build (see below)
open apple/build/fxmp.app
```

The script runs the logic tests, compiles the sources with `swiftc` once per
architecture (`-target <arch>-apple-macosx10.13`; arm64 comes out as 11.0, the
first macOS for Apple Silicon), joins them with `lipo`, writes the bundle
(`Info.plist` with the version of `src-tauri/tauri.conf.json`,
`NSLocalNetworkUsageDescription`, the icon, `ui/locales/*.json`), copies the
Swift runtime into `Contents/Frameworks` with `swift-stdlib-tool` (used only on
macOS before 10.14.4; the binary looks in `/usr/lib/swift` first), signs ad hoc
and prints the minimum macOS of each architecture. There is no Xcode project:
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
  "Unsupported genres" the names from the tags and Unknown), filter, several
  selected, Play selected, Add to playlist (mixes the selected genres into
  the playing playlist without stopping it), All (every genre), double-click
  plays one; a genre's context menu adds it to the playlist or merges it into
  a known genre ("Merge into…": a search field over the genres with tracks,
  every known genre while searching; not for Unknown); refresh / cancel the
  scan, with its progress and result.
- Playlist: every entry (loaded 200 at a time as it scrolls into view), the
  current one in bold, played ones grey, filters by text, genre (several),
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
  A double-click plays an album; the context menu, or "Add to playlist…" for
  the selection, plays an album or adds an album, a track or several tracks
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
  `fxmp-native` through the core. A new library that is on is scanned at once.
- Notifications: a new track shows `Artist – Title` and the year when the
  setting is on (`NSUserNotification`, the API macOS 10.13 has).
- Start at login: a LaunchAgent `~/Library/LaunchAgents/hr.pvt.fxmp.native.plist`
  (the native bundle id only; the Tauri app's login item is never touched)
  that runs the app with `--autostart`, read by macOS at the next login.
  `SMLoginItemSetEnabled` would need a login helper app inside the bundle and
  its own signing, `SMAppService` macOS 13: a LaunchAgent works on 10.13 with
  nothing else. At start an existing LaunchAgent that names another copy of
  the app (moved since) is written again; a start at login stays in the menu
  bar once a library is set up.
- The app menu (About, Settings…, Hide, Hide Others, Show All, Quit), Edit,
  Player and Window menus in the app's language (`appmenu.*` keys in
  `ui/locales`, which the web UI does not use). About shows the version, the
  build (commit and date, written into `Info.plist` by the build script) and a
  link to the project page.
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
- The menu bar item shows the track and has play/pause, next, previous, copy
  current song, show window and quit; media keys, Control Center and the Touch Bar work through
  `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter`. The log is
  `~/Library/Application Support/hr.pvt.fxmp.native/logs/fxmp.log`. SIGTERM
  quits like Cmd+Q (playlist and settings saved).

Not done yet: everything the Tauri app does on macOS is in; the iOS app,
the Metal visualization and distribution (signing, notarization) are the
next steps (see "Order of work").
Checked only by screenshots and through the core's API so far, not by
clicking: the context menus (the track menu with "Look up on" and its sites
was opened for screenshots with `FXMP_NATIVE_SHOW`), opening a lookup in the
browser, the genre filter's pull-down, the merge dialog, the reset and clear
questions, switching the mini player on and off by its buttons, dragging the
styled sliders (their hover and pressed looks were drawn for screenshots with
`FXMP_NATIVE_SLIDER_STATE`), choosing a slider style, a player look, the
microphone mode or the lookup service in Settings, answering the microphone
bar (shown for screenshots with a made-up `mic-ask` event; a real microphone
was not used) and a click on the playing title. Not yet tried on a real
macOS 10.13 Mac.

**Data during development.** The app always uses
`~/Library/Application Support/hr.pvt.fxmp.native` and the keychain service
`fxmp-native`. A DEBUG build (`--debug`) also reads `FXMP_NATIVE_DATA_DIR` (an
absolute folder) and `FXMP_NATIVE_KEYCHAIN_SERVICE`, so it can run on a
throwaway folder, and `FXMP_NATIVE_SHOW` (`playlist`, `playlist-all` — plays
every genre at the saved volume first, `artists`, `artists-open` — the first
artist and album opened, `unreadable`, `settings`, `settings-end`, `editor`,
`local`, `about`, `player` — the restored track shown at 40 % and the volume
at 65 % without playing, `mini` — the same in the mini player, `mini-empty`,
`mic` and `mini-mic` — the player or the mini player with the microphone
question open, `track-menu` and `lookup-menu` — the player's track menu or
its "Look up on" sites opened, `settings-mic` — Settings at the microphone
setting)
to open a view for a screenshot, `FXMP_NATIVE_APPEARANCE` (`light`, `dark`)
and `FXMP_NATIVE_SLIDER_STATE` (`hover`, `pressed`: every styled slider drawn
so). On a throwaway data folder no window size or place is remembered (they
would go to the real app's defaults).
With `FXMP_NATIVE_DATA_DIR` set, start at login writes its LaunchAgent into
`<that folder>/LaunchAgents`, never into `~/Library/LaunchAgents`:

```sh
open -n --env FXMP_NATIVE_DATA_DIR=/tmp/fxmp-native-try \
    --env FXMP_NATIVE_KEYCHAIN_SERVICE=fxmp-native-test apple/build/fxmp.app
```

## What is needed

- Xcode (current) and an Apple Developer Program membership for signing,
  notarization, TestFlight and the App Store.
- The Apple Rust targets: the macOS ones are installed; iOS needs
  `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`, built with
  `IPHONEOS_DEPLOYMENT_TARGET=12.0`.
- An old Intel Mac (or a macOS 10.13 virtual machine) to test the minimum.

## Open questions

- Does the macOS Tauri build stay once the native one is complete, or is it
  replaced?
- A Swift app for macOS before 10.14.4 carries the Swift runtime; the smoke
  test is a bare command-line tool and only ran on the current macOS. Whether
  the core runs on 10.13 is checked by the objects' minimum version so far;
  a real 10.13 Mac or virtual machine is still to try.
- How old is "old"? 10.13 is assumed. Going further back (10.12 and older)
  would need an older Xcode and gives up current Swift.
- Rewrite the core in Swift as well? Possible, but nothing gets older Macs
  this way; the hard part would be SMB (no maintained pure-Swift SMB2 client;
  AMSMB2 wraps the C library libsmb2, LGPL).
