# Native Apple apps (macOS, iOS): preparation

Status: steps 1 and 2 done (the logic is in `crates/app`, callable from Swift
through `crates/apple`); the native apps are not started (decided 2026-12-22).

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
   one does.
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
  `shutdown`. Ids are `Int64`, indexes and milliseconds `UInt64`.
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
