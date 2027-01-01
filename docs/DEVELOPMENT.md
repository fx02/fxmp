# fxmp development

Building, tests and internals. Design: [specs/2026-10-24-smb-music-player-design.md](superpowers/specs/2026-10-24-smb-music-player-design.md).

## Building

### macOS

From 0.2.0 the macOS app is the native one in `apple/macos` (Swift, AppKit,
macOS 10.13+) over the Rust core. Needs Xcode and
`rustup target add aarch64-apple-darwin x86_64-apple-darwin`; the Rust version
is pinned in `rust-toolchain.toml`.

```sh
scripts/package-macos.sh     # core + app + apple/build/dmg/fxmp_<version>_universal.dmg
scripts/build-macos-native.sh --debug   # a debug build in apple/build/fxmp.app
apple/macos/Tests/run.sh     # the app's Swift logic
apple/CoreSmokeTest/run.sh   # the core from Swift (after a core build)
```

`scripts/package-macos.sh` builds the core (`scripts/build-apple-core.sh`:
`apple/build/FxmpCore.xcframework` and the Swift bindings in
`apple/Generated/`, both ignored by git), the universal app (ad-hoc signed,
identifier `hr.pvt.fxmp`) and the disk image (`hdiutil`: `fxmp.app`, an
`Applications` link, the app icon as volume icon), and checks the image. The
version is the one in `src-tauri/tauri.conf.json`. Details:
[APPLE-NATIVE.md](APPLE-NATIVE.md). The icons are generated with
`src-tauri/icons/gen_app_icon.py` + `cargo tauri icon`.

A release build of the macOS app uses the installed app's data (the same
folders, keychain service and login item as the 0.1.x Tauri app, see the
[manual](MANUAL.md#where-the-app-keeps-its-data)); do not start one on a Mac
whose real fxmp data you want to keep apart. A debug build (`--debug`, bundle
id `hr.pvt.fxmp.dev`) never touches it: it keeps everything in
`~/Library/Application Support/hr.pvt.fxmp.dev` with the keychain service
`fxmp-dev`, or in the folder `FXMP_NATIVE_DATA_DIR` names with the keychain
service `FXMP_NATIVE_KEYCHAIN_SERVICE`:

```sh
open -n --env FXMP_NATIVE_DATA_DIR=$(mktemp -d) \
    --env FXMP_NATIVE_KEYCHAIN_SERVICE=fxmp-try apple/build/fxmp.app
```

### Android

`android/` is the native app (Kotlin, Jetpack Compose) over `crates/apple`, whose
UniFFI interface it shares with the Mac app; what only Android needs of the core
(passwords sealed by the Keystore) is in `crates/apple/src/android.rs`.

Building: JDK 17, the Android SDK with NDK 27 and
`rustup target add aarch64-linux-android armv7-linux-androideabi`, then

```sh
scripts/build-android.sh --debug   # hr.pvt.fxmp.dev, beside the real app
scripts/build-android.sh           # the signed release APK
```

The script builds the core, writes its Kotlin interface, the texts and the licences
to `android/app/generated` (ignored by git), runs the Kotlin tests and Gradle. After a
change in Kotlin only, `./gradlew assembleDebug` in `android/` is enough. A release is
signed with a key kept outside the repository (`FXMP_ANDROID_KEYS`, see the
script); an update must be signed with the same key.

### Windows

`crates/desktop` is fxmp for Windows: a Slint window (`ui/*.slint`, drawn by the
processor) over `crates/app`, as `apple/macos` is on macOS. `src/shell.rs` is the tray
icon, the media keys and the notifications, `src/windows.rs` what only Windows has,
`src/visual.rs` the visualization. Slint is used under its royalty-free licence, which
asks for the `AboutSlint` widget in About.

`scripts/build-windows.sh` cross-builds the installer and the portable zip on a Mac (what
it needs is in the script). The installer is Tauri's, around this exe as `fxmp.exe`, so
it takes the place of an installed earlier app. The `.msi` comes only from CI.

It also runs on a Mac, in a debug build with a data folder of its own:

```sh
SMP_DATA_DIR=/tmp/fxmp-dev cargo run -p fxmp-desktop
```

`FXMP_NATIVE_SHELL=1` adds the tray icon and the media keys there, and
`FXMP_NATIVE_DO="wait=2000;tab=settings;snap=/tmp/a.bmp;quit"` runs commands and
takes pictures of the window (`src/debug_script.rs`).

### The web version

`crates/web` serves the page in `ui/` over the core: commands are POSTs, events one
endless answer of JSON lines, and the player's sound another one (16-bit stereo,
48 kHz), which `web.js` plays with Web Audio. `web.js` stands in for Tauri's
`window.__TAURI__`, so the page itself is the web view app's. The core is built
without its `device` feature (no cpal, no ALSA).

```sh
FXMP_WEB_DATA=$(mktemp -d) FXMP_WEB_LISTEN=127.0.0.1:8337 cargo run -p fxmp-web
scripts/build-web.sh <outdir>    # the .deb for amd64 and arm64, in Docker
```

### The web view app

`src-tauri` and `ui` are the earlier Windows app (Tauri). It stays until the native one
has proved itself on real PCs: `scripts/build-windows-webview.sh` builds it as
`fxmp-webview_…`. It uses the same folders, passwords and single-instance window, so
only one of the two runs at a time.

### Release

1. Set the version in `src-tauri/tauri.conf.json` and the crates' `Cargo.toml`;
   move the done items in [ROADMAP.md](ROADMAP.md); update "What's new" in the
   README.
2. Run `cargo audit`. After a dependency change run `scripts/gen-licenses.py` and commit
   `ui/third-party-licenses.txt` (About shows it).
3. Run the tests (below), then build from the commit to be released:
   `scripts/package-macos.sh`, `scripts/build-windows.sh`,
   `scripts/build-windows-webview.sh`, `scripts/build-android.sh`,
   `scripts/build-web.sh` (needs Docker). They keep the builder's home folder out of
   the binaries (`scripts/rustc-remap.sh`).
4. Try each build: it starts, connects, plays.
5. Check that nothing private is in the changes: keys, passwords, addresses.
6. Push, wait for a green CI run, take its `.msi`.
7. Write `SHA256SUMS.txt` over all files (`shasum -a 256 *`), then publish the
   tag `v<version>` with the `.dmg`, the setup `.exe`, the `.msi`, the portable
   zip, the `.apk`, both `.deb` and the checksums.

## Visualization

The player's samples are taken from the mix before the volume by a lock-free
ring (`crates/core/src/audio/tap.rs`), which costs one atomic read when nobody
looks. The macOS app draws with Metal ([APPLE-NATIVE.md](APPLE-NATIVE.md)), the
Windows app on the processor (`crates/desktop/src/visual.rs`). Android draws the Mac's
effects with OpenGL ES 3: `visual.glsl` in `android/app/src/main/assets` is a port of
`apple/macos/Resources/visual.metal`, so a change to an effect goes into both. The web
view app uses Butterchurn in the page:

- `ui/vendor/butterchurn/` holds Butterchurn 2.6.7 and its presets 2.4.7 as
  published on npm, with their licences and checksums (its README says how to
  update them). `ui/visual.mjs` loads them when the view is first shown.
- `src-tauri/src/visual.rs` sends 1,024 samples per channel about 30 times a
  second over a Tauri channel, only while the page asks for them and the window
  can be seen.
- The page's CSP has `'unsafe-eval'` in `script-src` for this alone: a preset is
  a set of equations that Butterchurn compiles with `new Function`. Scripts
  still come only from the app (`'self'`), and nothing is loaded from outside.

`SMP_DEBUG_EDGE=1` parks a debug build's window at the screen's edge and
`SMP_DEBUG_JS=<script>` runs a script in the page, to look at the app with
`screencapture -l` without getting in the way.

## Translations

All user-facing texts, in the window and from the backend (menu bar menu,
error and status texts), live in `ui/locales/<code>.json`: flat `"area.name"`
keys, `{name}` placeholders, and plural texts as an object with one entry per
plural category of the language (`one`/`other` in English; `one`/`few`/`other`
in Croatian). English (`en.json`) is the fallback for any missing key. The
backend compiles the same files in (`crates/app/src/i18n.rs`) and hands them to
the window, so each text exists once.

To add a language, e.g. German (`de`):

1. Copy `ui/locales/en.json` to `ui/locales/de.json` and translate every value;
   set `"language.name"` to the language's own name ("Deutsch").
2. Add `("de", include_str!("../../../ui/locales/de.json"))` to `LOCALES` in
   `crates/app/src/i18n.rs`.
3. Add the language's plural rule to `PLURAL_RULES` and its categories to
   `PLURAL_CATEGORIES` in `ui/lib.mjs`.
4. Run `node --test ui/*.test.mjs`: it checks that the new file has exactly the
   same keys, placeholders and plural categories as `en.json`.

The language then appears in Settings → Language.

## Live tests and testing

```sh
cargo test --workspace            # without the live tests
node --test ui/*.test.mjs
cp .env.test.example .env.test    # fill in the details; the file is in .gitignore
cargo test -p fxmp-core --test smb_live -- --ignored --test-threads=1
cargo test -p fxmp live_ -- --ignored
```

Live tests (`cargo test -- --ignored`) only read from the server; nothing is written.

**Running a development build next to the installed app.** A debug build reads
`SMP_DATA_DIR`: when it is set, settings, the library and the playlist live in
that folder, passwords go to the keychain service `fxmp-dev`
instead of `fxmp`, and the build does not hand over to (or block) a
running installed app. Nothing of the installed app is read or written.
Release builds ignore the variable.

```sh
SMP_DATA_DIR=$(mktemp -d) cargo run -p fxmp
# afterwards: rm -rf that folder; security delete-generic-password -s fxmp-dev
```

A debug build never migrates from the installed old app's data. Without
`SMP_DATA_DIR` it does not migrate at all; with it, only from the folder in
`SMP_MIGRATE_FROM` (and from the old keychain service `smb-music-player-dev`),
so the migration can be tried on copies:

```sh
SMP_DATA_DIR=$(mktemp -d) SMP_MIGRATE_FROM=/path/to/a/copy cargo run -p fxmp
```
CI (`.github/workflows/build.yml`, on push to `main` and `feat/**` branches,
and manually) runs the tests and builds the native macOS app's `.dmg`
(`scripts/package-macos.sh`) and the native Windows `.msi`, setup `.exe` and portable zip as artifacts, after it
started the Windows app and took pictures of its window (an artifact too). Every action is pinned by commit SHA.
An Android job runs the Kotlin tests and checks that the APK builds (a debug build,
no artifact).
`.github/workflows/audit.yml` runs `cargo audit` when `Cargo.lock` changes and every
Monday, and fails on a library with a known vulnerability.

## SMB client

**Decision:** the pure-Rust crate [`smb`](https://crates.io/crates/smb) (smb-rs)
`=0.12.1`, in **async** mode, driven from a private tokio runtime
(`crates/core/src/source/smb.rs`). `libsmb2` over FFI was not needed.

**Spike (24 Oct 2026)** against both real servers (a Windows 10 PC
and an Unraid (Samba) NAS, one share with the music folder):

| Criterion | Windows 10 | Samba |
|---|---|---|
| listing `F/MP3` | yes | yes |
| 1 MB from offset 0 and from the middle of a file | yes | yes (see below) |
| wrong password → its own error (`Logon Failure 0xC000006D`) | yes | yes |

Three problems found in the crate along the way, and how they were solved:

1. **The synchronous (`multi_threaded`) mode loses data.** The receive loop reads
   the socket with a 100 ms timeout and `read_exact`; when a large READ response
   arrives in pieces more slowly than that, the bytes already read are thrown
   away, the stream falls apart ("bad magic") and the request times out after
   10 s. The async (tokio) backend does not have this problem, so it is used,
   and `MusicSource` stays blocking through `block_on`. Consequence: `SmbSource`
   methods must not be called from an async context (use `spawn_blocking`).
2. **No `TCP_NODELAY`.** Every request is sent in several small writes, so
   Nagle + delayed ACK add ~40–80 ms per request. `smb-transport` 0.12.1 is
   therefore vendored in `vendor/smb-transport` with one added line
   (`set_nodelay(true)`), see `vendor/smb-transport/SMP-PATCH.md`. Walking
   ~10,900 files: 255 s without the patch, 70 s with it.
3. **Listing a folder sometimes hangs until the timeout.** The `Directory::query`
   stream in `smb` 0.12.1 loses a wake-up (`notify_waiters` instead of
   `notify_one` in `poll_next`), so it does not send the final query and waits
   until the timeout, followed by a reconnect and a retry. On Samba
   a full walk (~59,400 files) ended with a `Timeout` error
   because of this. `smb` 0.12.1 is therefore vendored in `vendor/smb` with that
   change and a newer `sspi`, see `vendor/smb/SMP-PATCH.md`. Full Samba walk: `Timeout` after
   130 s without the patch, ~38 s without errors with it.

Other notes:
- Reads go in 256 KiB chunks (a read-ahead buffer per open file); a whole file
  is never downloaded.
- Every network operation has a 10 s timeout (`SourceError::Timeout`), except
  folder listing, which has 15 s. After a broken connection or a timeout the
  connection is re-established once (e.g. a half-open connection after sleep),
  and only then is the error returned.
- A subfolder that cannot be listed for a reason of its own (access denied,
  gone, I/O error) is skipped with a log entry. A dropped connection or a
  timeout aborts the whole walk with an error, otherwise the scanner would delete
  the tracks of the folders it did not walk. Failing to list the root is an
  error too.
- The walk lists up to 8 folders at once on the same connection (each on its own
  thread), so the order of the files found is not fixed. The error rules above
  apply the same way.
- The scanner (`scan`) opens new/changed files and reads their tags on 8
  parallel threads (`ScanOptions { workers }`); only the calling thread writes
  to the library, in transactions of 500. Measured on the Windows server, a first
  scan of 500 files: 28.0 s with one thread, 9.8 s with eight (2.8×).
  During a scan the genres are rebuilt after every 5000 new files or every
  30 s, whichever comes first, so the library is usable before the first scan
  ends.

Live tests (read-only, nothing is written to the servers):

```sh
cp .env.test.example .env.test   # fill in the details; the file is in .gitignore
cargo test -p fxmp-core --test smb_live -- --ignored --test-threads=1
```

The tests go to the main server and, if `SMB_TEST2_HOST` is set, also to the backup.
