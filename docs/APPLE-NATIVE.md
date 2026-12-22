# Native Apple apps (macOS, iOS): preparation

Status: step 1 done (the logic is in `crates/app`); the native apps are not
started (decided 2026-12-22).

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
   (`scripts/build-apple-core.sh`); a Swift test calls into Rust.
3. macOS app (AppKit): player, genres, playlist, settings, menu bar, media
   keys, Keychain. Run it next to the Tauri build until it does everything that
   one does.
4. iOS app: the same views in a phone layout, background playback, the lock
   screen.
5. Visualization in Metal on both.
6. Distribution: a signed, notarized macOS app; TestFlight and then the App
   Store for iOS (see the ROADMAP).

## What is needed

- Xcode (current) and an Apple Developer Program membership for signing,
  notarization, TestFlight and the App Store.
- `uniffi` in the Rust workspace and the Apple Rust targets
  (`rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-darwin`),
  built with `MACOSX_DEPLOYMENT_TARGET=10.13` and `IPHONEOS_DEPLOYMENT_TARGET=12.0`.
- An old Intel Mac (or a macOS 10.13 virtual machine) to test the minimum.

## Open questions

- Does the macOS Tauri build stay once the native one is complete, or is it
  replaced?
- How old is "old"? 10.13 is assumed. Going further back (10.12 and older)
  would need an older Xcode and gives up current Swift.
- Rewrite the core in Swift as well? Possible, but nothing gets older Macs
  this way; the hard part would be SMB (no maintained pure-Swift SMB2 client;
  AMSMB2 wraps the C library libsmb2, LGPL).
