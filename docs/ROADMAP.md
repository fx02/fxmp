# fxmp roadmap

What the owner asked for that is not done yet. The order is not a priority.

## Later

- **The web view app goes** (`src-tauri`, `ui`) once the native Windows app has proved
  itself for a while (tried on a real PC on 2026-12-31). The native one's visualization
  has six effects of its own instead of MilkDrop's presets.

## Planned: Linux (Fedora, Arch, Debian, RHEL)

The Tauri app builds for Linux as is, and the native Windows window (Slint) may too;
the work is packaging and the desktop parts.
- **Packages:** `.deb` (Debian, Ubuntu), `.rpm` (Fedora, RHEL), an AppImage
  (any distribution, also Arch), and a `PKGBUILD` for the AUR. CI builds them
  on an Ubuntu runner.
- **Needs on the system:** WebKitGTK 4.1, a Secret Service keyring (GNOME
  Keyring or KWallet) for the passwords, ALSA/PipeWire for sound,
  libayatana-appindicator for the tray icon. RHEL may lack a recent WebKitGTK:
  there the AppImage is the way.
- **Code:** `keyring` with its Linux backend; media keys through MPRIS
  (souvlaki already does it); "lower or pause for calls" through PipeWire
  (later, off until then); start at login through an XDG autostart file
  (tauri-plugin-autostart).
- **Checks:** start, tray, media keys, keyring and playback on Fedora, Debian
  and Arch (virtual machines).

## Planned: native Apple apps (macOS, iOS)

Swift (AppKit, UIKit) apps over the Rust core (UniFFI), down to macOS 10.13 so
older Macs run it, with Metal for the visualization.
Preparation and decisions: [APPLE-NATIVE.md](APPLE-NATIVE.md).

## Planned: iOS (iPhone, iPad)

A UIKit app over the core, like the Mac one; the Android app is the model for the views.
- **Needs:** a Mac with Xcode and an Apple Developer Program membership
  (99 USD a year) to put the app on a phone for longer than 7 days.
- **Code:** background playback (the `audio` background mode and an
  AVAudioSession in a small Swift plugin), Now Playing and the lock-screen
  controls (MPNowPlayingInfoCenter, MPRemoteCommandCenter), the Keychain for
  the passwords, and the local network permission text for SMB.
- **Distribution:** TestFlight first (up to 10,000 testers, a build lasts 90
  days, light review), then the App Store (full review: the reviewer needs a
  way to hear music, e.g. a demo share).

## Done
- **Fixes after the 0.2.1 review** (2027-01-01, 0.2.2): a row with a broken text costs the rescue of a damaged database only that row; the Windows app shows why it cannot start; the web version drops vanished devices and takes more connections.
- **A web version for a Debian server** (2026-12-31, 0.2.1): `crates/web`, one `.deb`, the sound plays in the browser.
- **Slider styles and player looks in the native Windows app** (2026-12-31, 0.2.1), as on macOS and Android.
- **Bans and the playlist survive a damaged database** (2026-12-31, 0.2.1): fxmp takes over what can still be read of a damaged `catalog.db` and scans for the rest.
- **Native Android and Windows apps** (2026-12-30, 0.2.1): fxmp has no web view on any system now. The Android app is written in Kotlin with Jetpack Compose over the same Rust core and draws the Mac's eight effects with OpenGL ES 3; the APK went from 34 to 19 MB and the memory in the emulator from about 130 MB (with the web view's own process) to 52 MB. Installed over the earlier app it keeps the settings, library and passwords. The Windows app (`crates/desktop`) is now the main one; the earlier one stays available as `fxmp-webview_…`.
- **The playlist's filter ignores accents** (2026-12-30, 0.2.1), as the search in Artists does.
- **Music on the phone** (2026-12-30, 0.2.1, Android): Settings → Libraries → Add local folder… asks for the permission to read music and for a folder in the phone's storage or on its memory card; the permission is asked for again if Android took it back.
- **Find a song** (2026-12-29, 0.2.1): the search in Artists also finds songs in the whole library, by the words of the title and the artist, without regard to accents or case (about 40 ms for 60,000 songs). They are listed below the artists, at most 100, and play or go into the playlist like any track.
- **"Call quality" note** (2026-12-29, 0.2.1): while the output device runs below 32 kHz (a headset a call app uses, or left that way) the player says so, naming the device and the rate; the tooltip says what to do.
- **SQLite updated** (2026-12-29, 0.2.1): 0.2.0 carried a version with a known vulnerability (RUSTSEC-2026-0459).
- **Visualization** (2026-12-25, 0.2.0): a view that moves with the music, full screen with a double click (double tap), next and previous effect, a change every 10 s to 5 min, 60 or 30 frames a second. macOS draws eight effects of its own with Metal; Windows and Android run Butterchurn (MilkDrop in WebGL 2) with 100 presets, bundled with the app. The samples come from the player before the volume. Nothing is drawn or computed while it cannot be seen or the music is paused.
- **Safer and clearer** (2026-12-25, 0.2.0): Settings lists the genre merges and can take one back (the tracks get their genre at once); fxmp asks before a playlist with tracks added by hand is replaced; a track in Artists can be played directly; "Show the current track" works in one click with a filter on; the microphone level can be set only where it is used; Ban in the menu bar or tray tells which track it was; Refresh library in the macOS Settings becomes Cancel while it runs; "RND" is now "Shuffle". macOS: Return plays and Delete removes the selected rows, Cmd-F searches, Cmd-L shows the current track, and Cmd-Left/Right move the cursor while typing instead of skipping tracks. The genre list and the playlist's filter lists take half the time or less with 180,000 tracks.
- **Native macOS app** (2026-12-24, 0.2.0): on macOS fxmp is now a native app (Swift and AppKit over the same Rust core, no web view) that runs on macOS 10.13 High Sierra and later, Intel and Apple Silicon; the Tauri app stays for Windows and Android. Installed over 0.1.x it continues where that one was: the same bundle id and ad-hoc signature identifier, data folder, keychain service, log and login item, and the slider style and player look are brought over from the web view once. A second launch brings the running app forward. Its own drag-to-install disk image (`scripts/package-macos.sh`), built in CI. Also: the pause symbol (and previous/next) sits in the middle of its button. Polish before release: the menu bar item works as the Tauri tray again (a click pauses, a double click skips, a right or Control-click opens the menu with Ban track, Genre, a volume slider in the menu and Output), the playlist's genre filter stays open while genres are ticked (a popover with a search field), a + on every album row in Artists, "Unsupported genres" as a real section header, buttons of one height in every player look, Space to pause, VoiceOver labels on symbol buttons, tidier spacing. On every platform: after the computer slept, a dead SMB connection is recognised as one, so fxmp reconnects at once and plays on (before, it was taken for a bad file: no reconnect, and 20 tracks skipped within a second). A track shorter than twice the crossfade no longer fades out from its start (the crossfade is capped at half of the shorter track).
- **Headset back to full quality after a call** (2026-12-23, 0.1.10, macOS): a call app (Teams) that uses a headset's microphone drops the device to 8 or 16 kHz and leaves it there, and fxmp played at that rate. While its output device runs below 32 kHz fxmp checks every 5 s whether any app records; once none does, it sets the device back to the last music rate it saw on it (else 48 kHz, else its highest rate up to 48 kHz), one try per device. A rate change now reopens the same device at the new rate instead of falling back to the default one. Setting "Restore the headset's sample rate after calls", on by default. Also: a refresh that meets a running library check waits for its answer. And after a network failure the next track waits 1, 2, 4, then 8 s (a skip by the listener does not): with a dead share, the player used to fail 20 tracks within one second and the window flickered through them (after the Mac slept this still happened until 0.2.0: the SMB library reported its dead connection with an error fxmp took for a bad file). And a paused track inside its last crossfade seconds (a playlist restored paused near a track's end, or a track shorter than the crossfade) no longer starts the crossfade unheard and walks on through the playlist.
- **Why it cannot connect** (2026-12-22, 0.1.9): the status and a popup say whether the password was refused, the share or folder is missing, or the server does not answer, naming the server; Change password opens its field. The log keeps the server's own error. macOS builds are signed with the stable identifier `hr.pvt.fxmp` and say why they need the local network, so the Local Network permission survives updates (before, every build had a new identifier and lost it: "No route to host").
- **"Cannot connect" with Retry** (2026-11-23): the status names the share that did not answer, with no VPN guess, and a Retry button reconnects at once.
- **Android app** (2026-11-21): test APK for Android 8+ (arm64, armv7), playback with the screen off, passwords in the Android Keystore.
- **Unsupported genres** (2026-11-21): tag names that are no known genre get their own section instead of Unknown.
- **App icon** (2026-11-17): smaller, regular-weight "fxmp" text and a larger, centred play triangle (`src-tauri/icons/gen_app_icon.py`).
