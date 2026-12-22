# Native Apple apps (macOS, iOS): preparation

Status: steps 1 and 2 done (the logic is in `crates/app`, callable from Swift
through `crates/apple`); step 3, the macOS app, has its first version in
`apple/macos` (player, genres, playlist, libraries, menu bar, media keys); the
iOS app is not started (decided 2026-12-22).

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
  `setLanguage`, `shutdown`. Ids are `Int64`, indexes and milliseconds
  `UInt64`.
- `initLogging(logDir:)` (a free function, before `FxmpCore`): the core's log
  goes to stderr and to `fxmp.log` in that folder (`info`, the `smb` crate from
  `warn`, UTC times; rotated at 2 MB into `fxmp.old.log`).
- `EventSink` (a Swift class): `event(name:json:)` with the web UI's event
  names (`now-playing`, `connection-status`, `scan-progress`, `genres-changed`
  …), `alert(text:)` and `notify(title:body:)`. Called from background threads.
- Every method `throws FxmpError`: `Failed` (a message for the user),
  `InvalidArgument` (bad JSON or configuration) or `Panic` (a bug in Rust; a
  panic never crosses into Swift).
- Every method blocks: call it off the main thread.
- Start at login is not offered yet: saving settings with it on saves them and
  then fails with the "start at login" error; step 3 adds it in Swift.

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
and runs both: a fresh temporary data folder, the keychain service
`fxmp-native-test` (nothing is written to it), reads of settings, libraries,
genres, connection, scan and playlist, a refused bad JSON and a refused `fxmp`
service. It exits 1 on any failure.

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
  top; Genres, Playlist and Settings in tabs), the library form, the menu bar
  item and the media controls.

What it does: now playing (title, artist, album and year, genre), play/pause,
previous, next, ban (with a question), position slider with times (from the
`position` event), volume; the connection status line in the web UI's words,
with Retry when the music cannot be read. Genres: filter, several selected,
Play selected, double-click plays one; refresh / cancel the scan, with its
progress and result. Playlist: every entry (loaded 200 at a time as it scrolls
into view), the current one in bold, played ones grey, a text filter,
Randomize, Remove, Show current. Settings: the libraries (on/off, add an SMB
server, edit, remove, test the connection, refresh) and the language. The
library form has the main and an optional backup server, each with its own
test; the first library's servers are saved with `saveSettings`, the others
with `saveLibrary`; passwords go to the keychain service `fxmp-native` through
the core. The menu bar item shows the track and has play/pause, next,
previous, show window and quit; media keys, Control Center and the Touch Bar
work through `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter`. The log is
`~/Library/Application Support/hr.pvt.fxmp.native/logs/fxmp.log`. Closing the
window keeps the app in the menu bar; the Dock icon brings the window back.

Not done yet: local-folder libraries (listed, switched and removed, but not
added or edited), the Artists and Unreadable views, genre merges, adding to the
playlist and moving entries, playlist export, banned tracks and unban, the
playback settings (output device, crossfade, normalization, speakers),
notifications on/off, start at login, the microphone, reset and clear, the
mini player, lookups, the About box's build details. The app's own menus
(Edit, Window, Hide) are in English: those words have no keys in
`ui/locales`. Not yet tried on a real macOS 10.13 Mac.

**Data during development.** The app always uses
`~/Library/Application Support/hr.pvt.fxmp.native` and the keychain service
`fxmp-native`. A DEBUG build (`--debug`) also reads `FXMP_NATIVE_DATA_DIR` (an
absolute folder) and `FXMP_NATIVE_KEYCHAIN_SERVICE`, so it can run on a
throwaway folder, and `FXMP_NATIVE_SHOW` (`playlist`, `settings`, `editor`) to
open a view for a screenshot:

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
