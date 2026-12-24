//! fxmp for Swift: [`FxmpCore`] is [`fxmp_app::App`] through UniFFI. Simple
//! arguments cross as plain types; settings, libraries, genres, the playlist and
//! the other payloads cross as JSON strings, exactly the serde payloads the web UI
//! gets (Swift decodes them with `Codable`). Events reach Swift through
//! [`EventSink`] with the web UI's event names and JSON payloads.
//!
//! Every method blocks: call it off the main thread. A panic in Rust comes back
//! as [`FxmpError::Panic`], never across the FFI boundary.

use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use fxmp_app::api::AddAt;
use fxmp_app::credentials::{self, CredentialStore, Keychain};
use fxmp_app::logfile::LogSink;
use fxmp_app::state::Platform;
use fxmp_app::{devdata, migrate, App, Host};
use serde::de::DeserializeOwned;
use serde::Serialize;

uniffi::setup_scaffolding!();

/// The Tauri app's data folder name (its bundle identifier).
const TAURI_IDENTIFIER: &str = "hr.pvt.fxmp";

/// Where the core keeps its data and passwords.
#[derive(Debug, Clone, uniffi::Record)]
pub struct CoreConfig {
    /// Absolute path of the folder for settings, catalog and playlist (created
    /// if missing).
    pub data_dir: String,
    /// Keychain service the library passwords are stored under. Never the Tauri
    /// app's ("fxmp", "fxmp-dev") or SMB Music Player's.
    pub keychain_service: String,
}

/// What the core tells the app; called from background threads.
#[uniffi::export(with_foreign)]
pub trait EventSink: Send + Sync {
    /// A UI event (`now-playing`, `connection-status`, `scan-progress` …) with
    /// its JSON payload (`null` for none).
    fn event(&self, name: String, json: String);
    /// A warning the user must see.
    fn alert(&self, text: String);
    /// A system notification.
    fn notify(&self, title: String, body: String);
    /// Switches start at login on or off; returns why it failed (`None`: done).
    fn set_autostart(&self, enabled: bool) -> Option<String>;
}

#[derive(Debug, uniffi::Error)]
pub enum FxmpError {
    /// The operation failed; `message` is for the user (in the app's language).
    Failed { message: String },
    /// An argument (a JSON payload, the configuration) is not valid.
    InvalidArgument { message: String },
    /// A bug: Rust panicked.
    Panic { message: String },
}

impl std::fmt::Display for FxmpError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FxmpError::Failed { message }
            | FxmpError::InvalidArgument { message }
            | FxmpError::Panic { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for FxmpError {}

type Res<T> = Result<T, FxmpError>;

fn failed(message: String) -> FxmpError {
    FxmpError::Failed { message }
}

/// Runs `f`, turning a panic into [`FxmpError::Panic`].
fn guard<T>(f: impl FnOnce() -> Res<T>) -> Res<T> {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|panic| {
        let message = panic
            .downcast_ref::<&str>()
            .map(|s| s.to_string())
            .or_else(|| panic.downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "unknown panic".into());
        Err(FxmpError::Panic { message })
    })
}

fn to_json<T: Serialize>(value: &T) -> Res<String> {
    serde_json::to_string(value).map_err(|e| failed(e.to_string()))
}

fn from_json<T: DeserializeOwned>(what: &str, json: &str) -> Res<T> {
    serde_json::from_str(json).map_err(|e| FxmpError::InvalidArgument {
        message: format!("{what}: {e}"),
    })
}

/// Reads a serde enum from its saved name ("lastfm", "lower" …).
fn from_id<T: DeserializeOwned>(what: &str, id: &str) -> Res<T> {
    serde_json::from_value(serde_json::Value::String(id.to_string())).map_err(|e| {
        FxmpError::InvalidArgument {
            message: format!("{what}: {e}"),
        }
    })
}

fn index(value: u64) -> Res<usize> {
    usize::try_from(value).map_err(|e| FxmpError::InvalidArgument {
        message: e.to_string(),
    })
}

/// The keychain services the native app must never use: the Tauri app's and
/// SMB Music Player's.
const FOREIGN_SERVICES: [&str; 4] = [
    credentials::SERVICE,
    devdata::DEV_SERVICE,
    migrate::OLD_SERVICE,
    migrate::OLD_DEV_SERVICE,
];

/// Checks `config` and returns the data folder.
fn check_config(config: &CoreConfig) -> Res<PathBuf> {
    let invalid = |message: String| FxmpError::InvalidArgument { message };
    let service = config.keychain_service.trim();
    if service.is_empty() {
        return Err(invalid("the keychain service is empty".into()));
    }
    if FOREIGN_SERVICES.contains(&service) {
        return Err(invalid(format!(
            "keychain service \"{service}\" belongs to another app"
        )));
    }
    let dir = PathBuf::from(&config.data_dir);
    if !dir.is_absolute() {
        return Err(invalid(format!(
            "the data folder must be an absolute path: {}",
            config.data_dir
        )));
    }
    let name = dir.file_name().and_then(|n| n.to_str()).unwrap_or_default();
    if name == TAURI_IDENTIFIER || name == migrate::OLD_IDENTIFIER {
        return Err(invalid(format!(
            "the data folder belongs to another app: {}",
            dir.display()
        )));
    }
    Ok(dir)
}

/// [`EventSink`] as the app's [`Host`].
struct SinkHost(Arc<dyn EventSink>);

impl Host for SinkHost {
    fn emit(&self, event: &str, payload: serde_json::Value) {
        self.0.event(event.to_string(), payload.to_string());
    }

    fn alert(&self, text: &str) {
        self.0.alert(text.to_string());
    }

    fn notify(&self, title: &str, body: &str) {
        self.0.notify(title.to_string(), body.to_string());
    }

    /// The app writes or removes its login item.
    fn set_autostart(&self, enabled: bool) -> Result<(), String> {
        match self.0.set_autostart(enabled) {
            None => Ok(()),
            Some(error) => Err(error),
        }
    }
}

/// The running app: settings, libraries, the player, the playlist and scans.
#[derive(uniffi::Object)]
pub struct FxmpCore {
    app: App,
}

#[uniffi::export]
impl FxmpCore {
    /// Opens settings, catalog and player in `config.data_dir` and starts the
    /// background work; events go to `sink`.
    #[uniffi::constructor]
    pub fn new(config: CoreConfig, sink: Arc<dyn EventSink>) -> Res<Arc<Self>> {
        guard(|| {
            let dir = check_config(&config)?;
            // One core per process: the service name lives as long as it does.
            let service: &'static str =
                Box::leak(config.keychain_service.trim().to_string().into_boxed_str());
            let platform = Platform {
                default_dirs: Box::new(move || Ok((dir.clone(), dir))),
                credentials: Some(Box::new(move |_data_dir| {
                    Arc::new(Keychain { service }) as Arc<dyn CredentialStore>
                })),
                fixed_dirs: true,
            };
            let app = App::start(Arc::new(SinkHost(sink)), platform).map_err(failed)?;
            Ok(Arc::new(FxmpCore { app }))
        })
    }

    /// Saves the playlist and the settings (on quit).
    pub fn shutdown(&self) -> Res<()> {
        guard(|| {
            self.app.shutdown();
            Ok(())
        })
    }

    /// The settings (JSON `Settings`).
    pub fn settings(&self) -> Res<String> {
        guard(|| to_json(&self.app.settings()))
    }

    /// Saves `settings_json` (JSON `Settings`); a password given is stored for
    /// the first library's primary or secondary server.
    pub fn save_settings(
        &self,
        settings_json: String,
        primary_password: Option<String>,
        secondary_password: Option<String>,
    ) -> Res<()> {
        guard(|| {
            let settings = from_json("settings", &settings_json)?;
            self.app
                .save_settings(settings, primary_password, secondary_password)
                .map_err(failed)
        })
    }

    /// The libraries (JSON array of `LibraryInfo`).
    pub fn libraries(&self) -> Res<String> {
        guard(|| to_json(&self.app.libraries().map_err(failed)?))
    }

    /// Adds (id 0) or changes a library (JSON `Library`); returns its JSON
    /// `LibraryInfo`.
    pub fn save_library(
        &self,
        library_json: String,
        primary_password: Option<String>,
        secondary_password: Option<String>,
    ) -> Res<String> {
        guard(|| {
            let library = from_json("library", &library_json)?;
            let saved = self
                .app
                .save_library(library, primary_password, secondary_password)
                .map_err(failed)?;
            to_json(&saved)
        })
    }

    pub fn set_library_enabled(&self, id: i64, enabled: bool) -> Res<()> {
        guard(|| self.app.set_library_enabled(id, enabled).map_err(failed))
    }

    pub fn remove_library(&self, id: i64) -> Res<()> {
        guard(|| self.app.remove_library(id).map_err(failed))
    }

    /// Tests a server (`which`: "primary" or "secondary"; `server_json`: a JSON
    /// `ServerConfig` from the form, else the saved one). Returns the JSON
    /// status string (`"ok"` …).
    pub fn test_connection(
        &self,
        library: Option<i64>,
        which: String,
        server_json: Option<String>,
        password: Option<String>,
    ) -> Res<String> {
        guard(|| {
            let server = server_json
                .map(|json| from_json("server", &json))
                .transpose()?;
            let status = self
                .app
                .test_connection(library, which, server, password)
                .map_err(failed)?;
            to_json(&status)
        })
    }

    pub fn retry_connection(&self) -> Res<()> {
        guard(|| self.app.retry_connection().map_err(failed))
    }

    /// The connection status (JSON `StatusPayload`, or `null`).
    pub fn connection_status(&self) -> Res<String> {
        guard(|| to_json(&self.app.connection_status().map_err(failed)?))
    }

    /// The genres (JSON array of `Genre`).
    pub fn genres(&self) -> Res<String> {
        guard(|| to_json(&self.app.genres().map_err(failed)?))
    }

    /// Shuffles the genres `keys` (empty: everything) into the playlist and plays it.
    pub fn play_genres(&self, keys: Vec<String>) -> Res<()> {
        guard(|| self.app.play_genres(keys).map_err(failed))
    }

    pub fn toggle_pause(&self) -> Res<()> {
        guard(|| self.app.toggle_pause().map_err(failed))
    }

    pub fn next(&self) -> Res<()> {
        guard(|| self.app.next().map_err(failed))
    }

    pub fn previous(&self) -> Res<()> {
        guard(|| self.app.previous().map_err(failed))
    }

    pub fn seek(&self, ms: u64) -> Res<()> {
        guard(|| self.app.seek(ms).map_err(failed))
    }

    /// Volume 0.0 … 1.0.
    pub fn set_volume(&self, volume: f32) -> Res<()> {
        guard(|| self.app.set_volume(volume).map_err(failed))
    }

    /// The track playing (JSON `NowPlaying`, or `null`).
    pub fn now_playing(&self) -> Res<String> {
        guard(|| to_json(&self.app.now_playing().map_err(failed)?))
    }

    /// The position in the track (JSON `PositionPayload`, or `null`).
    pub fn position(&self) -> Res<String> {
        guard(|| to_json(&self.app.position().map_err(failed)?))
    }

    /// A page of the playlist (JSON `PlaylistPage`); `filter_json`: a JSON
    /// `QueueFilter`.
    pub fn playlist(&self, offset: u64, limit: u64, filter_json: Option<String>) -> Res<String> {
        guard(|| {
            let filter = filter_json
                .map(|json| from_json("filter", &json))
                .transpose()?;
            let page = self
                .app
                .playlist(index(offset)?, index(limit)?, filter)
                .map_err(failed)?;
            to_json(&page)
        })
    }

    pub fn playlist_randomize(&self) -> Res<()> {
        guard(|| self.app.playlist_randomize().map_err(failed))
    }

    /// Removes the entry at `index` if it still is track `id`.
    pub fn playlist_remove(&self, index: u64, id: i64) -> Res<()> {
        guard(|| {
            self.app
                .playlist_remove(self::index(index)?, id)
                .map_err(failed)
        })
    }

    pub fn start_scan(&self) -> Res<()> {
        guard(|| self.app.start_scan().map_err(failed))
    }

    pub fn cancel_scan(&self) -> Res<()> {
        guard(|| self.app.cancel_scan().map_err(failed))
    }

    /// The scan state (JSON `ScanStatus`).
    pub fn scan_status(&self) -> Res<String> {
        guard(|| to_json(&self.app.scan_status().map_err(failed)?))
    }

    pub fn ban_current(&self) -> Res<()> {
        guard(|| self.app.ban_current().map_err(failed))
    }

    /// The banned tracks (JSON array of `BannedTrack`).
    pub fn banned(&self) -> Res<String> {
        guard(|| to_json(&self.app.banned().map_err(failed)?))
    }

    pub fn unban(&self, id: i64) -> Res<()> {
        guard(|| self.app.unban(id).map_err(failed))
    }

    /// Tests a local folder: JSON status string (`"ok"` or `"missing"`).
    pub fn test_folder(&self, path: String) -> Res<String> {
        guard(|| to_json(&self.app.test_folder(path).map_err(failed)?))
    }

    /// Adds the genres' tracks to the playing playlist; returns how many.
    pub fn playlist_add_genres(&self, keys: Vec<String>) -> Res<u64> {
        guard(|| {
            let added = self.app.playlist_add_genres(keys).map_err(failed)?;
            Ok(added as u64)
        })
    }

    /// Moves the entry at `from` (if it still is track `id`) to `to`.
    pub fn playlist_move(&self, from: u64, to: u64, id: i64) -> Res<()> {
        guard(|| {
            self.app
                .playlist_move(index(from)?, index(to)?, id)
                .map_err(failed)
        })
    }

    /// Plays the entry at `index` (if it still is track `id`) now.
    pub fn playlist_jump(&self, index: u64, id: i64) -> Res<()> {
        guard(|| {
            self.app
                .playlist_jump(self::index(index)?, id)
                .map_err(failed)
        })
    }

    /// A new empty playlist; the playing track plays on.
    pub fn playlist_new(&self) -> Res<()> {
        guard(|| self.app.playlist_new().map_err(failed))
    }

    /// Suggestions for the export dialog (JSON `ExportHint`).
    pub fn playlist_export_hint(&self) -> Res<String> {
        guard(|| to_json(&self.app.playlist_export_hint().map_err(failed)?))
    }

    /// Writes the playlist (what `filter_json`, a JSON `QueueFilter`, leaves of it)
    /// as `.m3u8` to `path`; returns the JSON `Exported` (count and path).
    pub fn playlist_export(&self, path: String, filter_json: Option<String>) -> Res<String> {
        guard(|| {
            let filter = filter_json
                .map(|json| from_json("filter", &json))
                .transpose()?;
            let done = self
                .app
                .playlist_export(PathBuf::from(path), filter)
                .map_err(failed)?;
            to_json(&done)
        })
    }

    /// The output devices' names (JSON array of strings).
    pub fn devices(&self) -> Res<String> {
        guard(|| to_json(&self.app.devices().map_err(failed)?))
    }

    /// `None`: the system's default output.
    pub fn set_device(&self, name: Option<String>) -> Res<()> {
        guard(|| self.app.set_device(name).map_err(failed))
    }

    /// Crossfade on or off and its length (1 … 10 s).
    pub fn set_crossfade(&self, enabled: bool, secs: u8) -> Res<()> {
        guard(|| {
            self.app
                .set_crossfade(enabled, secs.clamp(1, 10))
                .map_err(failed)
        })
    }

    pub fn set_normalize(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_normalize(on).map_err(failed))
    }

    pub fn set_fill_speakers(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_fill_speakers(on).map_err(failed))
    }

    pub fn set_resume_autoplay(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_resume_autoplay(on).map_err(failed))
    }

    pub fn set_close_to_tray(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_close_to_tray(on).map_err(failed))
    }

    pub fn set_notify(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_notify(on).map_err(failed))
    }

    /// The mini player on or off (saved; the app sizes its own windows).
    pub fn set_mini(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_mini(on).map_err(failed))
    }

    /// Switches the login item (through `EventSink::set_autostart`), then saves
    /// the setting.
    pub fn set_autostart(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_autostart(on).map_err(failed))
    }

    /// Switches the language of the core's texts ("en", "hr") and saves it.
    pub fn set_language(&self, lang: String) -> Res<()> {
        guard(|| self.app.set_language(lang).map_err(failed))
    }

    /// The genres and years in the playlist, for its filters (JSON
    /// `PlaylistFacets`).
    pub fn playlist_facets(&self) -> Res<String> {
        guard(|| to_json(&self.app.playlist_facets().map_err(failed)?))
    }

    /// "Play filtered": a new shuffled playlist of what `filter_json` (a JSON
    /// `QueueFilter`) leaves of this one.
    pub fn playlist_play_filtered(&self, filter_json: String) -> Res<()> {
        guard(|| {
            let filter = from_json("filter", &filter_json)?;
            self.app.playlist_play_filtered(filter).map_err(failed)
        })
    }

    /// Adds tracks by hand; returns how many (banned and unknown ones are left out).
    pub fn playlist_add(&self, ids: Vec<i64>, at: AddPosition) -> Res<u64> {
        guard(|| {
            let added = self.app.playlist_add(ids, at.into()).map_err(failed)?;
            Ok(added as u64)
        })
    }

    /// Adds an album's tracks in order; returns how many.
    pub fn playlist_add_album(&self, artist: String, album: String, at: AddPosition) -> Res<u64> {
        guard(|| {
            let added = self
                .app
                .playlist_add_album(artist, album, at.into())
                .map_err(failed)?;
            Ok(added as u64)
        })
    }

    /// Plays an album in its order.
    pub fn play_album(&self, artist: String, album: String) -> Res<()> {
        guard(|| self.app.play_album(artist, album).map_err(failed))
    }

    /// The artists (JSON array of strings; "" is the unknown artist).
    pub fn artists(&self) -> Res<String> {
        guard(|| to_json(&self.app.artists().map_err(failed)?))
    }

    /// An artist's albums (JSON array of `Album`).
    pub fn albums(&self, artist: String) -> Res<String> {
        guard(|| to_json(&self.app.albums(artist).map_err(failed)?))
    }

    /// An album's tracks (JSON array of `AlbumTrack`).
    pub fn album_tracks(&self, artist: String, album: String) -> Res<String> {
        guard(|| to_json(&self.app.album_tracks(artist, album).map_err(failed)?))
    }

    /// The display names of all known genres: the choices for "Merge into…".
    pub fn known_genres(&self) -> Res<Vec<String>> {
        guard(|| Ok(self.app.known_genres()))
    }

    /// Merges genre `from_key` into the known genre `into_display`.
    pub fn merge_genre(&self, from_key: String, into_display: String) -> Res<()> {
        guard(|| self.app.merge_genre(from_key, into_display).map_err(failed))
    }

    /// The unreadable files (JSON array of `UnreadableRow`).
    pub fn unreadable(&self) -> Res<String> {
        guard(|| to_json(&self.app.unreadable().map_err(failed)?))
    }

    pub fn unreadable_count(&self) -> Res<u64> {
        guard(|| Ok(self.app.unreadable_count().map_err(failed)? as u64))
    }

    /// Lets an unreadable track (`id`), or all of them (`None`), play again.
    pub fn retry_unreadable(&self, id: Option<i64>) -> Res<()> {
        guard(|| self.app.retry_unreadable(id).map_err(failed))
    }

    /// "Reset settings to defaults"; with `forget_servers` also the servers and
    /// their keychain passwords. Returns the new JSON `Settings`.
    pub fn reset_settings(&self, forget_servers: bool) -> Res<String> {
        guard(|| to_json(&self.app.reset_settings(forget_servers).map_err(failed)?))
    }

    /// "Clear library".
    pub fn clear_library(&self) -> Res<()> {
        guard(|| self.app.clear_library().map_err(failed))
    }

    /// "Restore the headset's sample rate after calls".
    pub fn set_restore_rate(&self, on: bool) -> Res<()> {
        guard(|| self.app.set_restore_rate(on).map_err(failed))
    }

    /// The current song as "Artist – Title (Year)", for copying; `None` when
    /// nothing is loaded.
    pub fn current_song_text(&self) -> Res<Option<String>> {
        guard(|| self.app.current_song_text().map_err(failed))
    }

    /// "While the microphone is in use": `mode` is `off`, `ask`, `lower` or
    /// `pause`; `level` the lowered volume in % (at most 80); `apps` the apps
    /// that count (Windows only; blank: any).
    pub fn set_mic(&self, mode: String, level: u8, apps: String) -> Res<()> {
        guard(|| {
            let mode = from_id("mic mode", &mode)?;
            self.app.set_mic(mode, level, apps).map_err(failed)
        })
    }

    /// The answer to the `mic-ask` question: `lower`, `pause` or `ignore`.
    pub fn mic_respond(&self, answer: String) -> Res<()> {
        guard(|| {
            let answer = from_id("answer", &answer)?;
            self.app.mic_respond(answer).map_err(failed)
        })
    }

    /// The lookup sites in menu order (JSON array of `{id, name}`).
    pub fn lookup_services(&self) -> Res<String> {
        guard(|| to_json(&self.app.lookup_services()))
    }

    /// "Default lookup service": a site's id, or `none`.
    pub fn set_lookup_service(&self, service: String) -> Res<()> {
        guard(|| {
            let service = from_id("lookup service", &service)?;
            self.app.set_lookup_service(service).map_err(failed)
        })
    }

    /// The search URL for `artist` and `title` (the artist alone without a
    /// title) on `service` (a site's id; the default one when `None`); `None`
    /// when looking up is switched off.
    pub fn lookup_url(
        &self,
        service: Option<String>,
        artist: String,
        title: Option<String>,
    ) -> Res<Option<String>> {
        guard(|| {
            let service = service
                .map(|id| from_id("lookup service", &id))
                .transpose()?;
            self.app
                .lookup_url(service, &artist, title.as_deref())
                .map_err(failed)
        })
    }

    /// The search URL for the current song on the default service; `None` when
    /// looking up is switched off.
    pub fn current_lookup_url(&self) -> Res<Option<String>> {
        guard(|| self.app.current_lookup_url().map_err(failed))
    }
}

/// Where hand-added tracks go.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AddPosition {
    /// Right after the current track ("Play next").
    Next,
    /// At the end ("Add to end").
    End,
}

impl From<AddPosition> for AddAt {
    fn from(at: AddPosition) -> AddAt {
        match at {
            AddPosition::Next => AddAt::Next,
            AddPosition::End => AddAt::End,
        }
    }
}

/// Where the log goes: stderr, and `fxmp.log` in the folder once attached.
static LOG_SINK: OnceLock<LogSink> = OnceLock::new();
static LOGGER: AppleLogger = AppleLogger;

/// The `log` output of the core (and its crates): `info`, `smb` only from `warn`.
struct AppleLogger;

impl AppleLogger {
    fn wanted(target: &str, level: log::Level) -> bool {
        let noisy = target == "smb" || target.starts_with("smb::");
        level
            <= if noisy {
                log::Level::Warn
            } else {
                log::Level::Info
            }
    }
}

impl log::Log for AppleLogger {
    fn enabled(&self, metadata: &log::Metadata) -> bool {
        Self::wanted(metadata.target(), metadata.level())
    }

    fn log(&self, record: &log::Record) {
        if !self.enabled(record.metadata()) {
            return;
        }
        let Some(sink) = LOG_SINK.get() else { return };
        let line = format!(
            "[{} {:<5} {}] {}\n",
            utc_timestamp(SystemTime::now()),
            record.level(),
            record.target(),
            record.args()
        );
        let mut sink = sink.clone();
        let _ = sink.write_all(line.as_bytes());
    }

    fn flush(&self) {
        if let Some(sink) = LOG_SINK.get() {
            let _ = sink.clone().flush();
        }
    }
}

/// `time` as "2026-12-22T09:05:03Z" (UTC).
fn utc_timestamp(time: SystemTime) -> String {
    let secs = time.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let (days, rest) = ((secs / 86_400) as i64, secs % 86_400);
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
        rest / 3600,
        rest / 60 % 60,
        rest % 60
    )
}

/// Sends the core's log to stderr and to `fxmp.log` in `log_dir` (created if
/// missing; rotated at 2 MB). Call once, before [`FxmpCore::new`]; a second call
/// moves the file. Returns the log file's path.
#[uniffi::export]
pub fn init_logging(log_dir: String) -> Res<String> {
    guard(|| {
        let dir = PathBuf::from(&log_dir);
        if !dir.is_absolute() {
            return Err(FxmpError::InvalidArgument {
                message: format!("the log folder must be an absolute path: {log_dir}"),
            });
        }
        let sink = LOG_SINK.get_or_init(LogSink::default);
        let path = sink.attach(&dir).map_err(|e| failed(e.to_string()))?;
        if log::set_logger(&LOGGER).is_ok() {
            log::set_max_level(log::LevelFilter::Info);
        }
        log::info!(
            "fxmp native core {} log: {}",
            env!("CARGO_PKG_VERSION"),
            path.display()
        );
        Ok(path.display().to_string())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(dir: &str, service: &str) -> CoreConfig {
        CoreConfig {
            data_dir: dir.into(),
            keychain_service: service.into(),
        }
    }

    #[test]
    fn the_tauri_apps_keychain_and_folders_are_refused() {
        for service in ["fxmp", "fxmp-dev", "smb-music-player", " fxmp ", ""] {
            assert!(
                check_config(&config("/tmp/x", service)).is_err(),
                "{service:?}"
            );
        }
        for dir in [
            "/Users/a/Library/Application Support/hr.pvt.fxmp",
            "/Users/a/Library/Application Support/hr.pvt.smb-music-player",
            "relative/dir",
        ] {
            assert!(
                check_config(&config(dir, "fxmp-native-test")).is_err(),
                "{dir}"
            );
        }
        assert_eq!(
            check_config(&config("/tmp/fxmp-native", "fxmp-native")).unwrap(),
            PathBuf::from("/tmp/fxmp-native")
        );
    }

    #[test]
    fn a_panic_becomes_an_error() {
        let result: Res<()> = guard(|| panic!("boom"));
        match result {
            Err(FxmpError::Panic { message }) => assert_eq!(message, "boom"),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn timestamps_are_utc_dates() {
        use std::time::Duration;
        assert_eq!(utc_timestamp(UNIX_EPOCH), "1970-01-01T00:00:00Z");
        let t = UNIX_EPOCH + Duration::from_secs(1_797_930_303);
        assert_eq!(utc_timestamp(t), "2026-12-22T09:05:03Z");
        let leap = UNIX_EPOCH + Duration::from_secs(951_782_400);
        assert_eq!(utc_timestamp(leap), "2000-02-29T00:00:00Z");
    }

    #[test]
    fn smb_logs_only_warnings() {
        assert!(AppleLogger::wanted("fxmp_app::state", log::Level::Info));
        assert!(!AppleLogger::wanted("fxmp_app::state", log::Level::Debug));
        assert!(!AppleLogger::wanted("smb::session", log::Level::Info));
        assert!(AppleLogger::wanted("smb", log::Level::Warn));
        assert!(AppleLogger::wanted("smbx", log::Level::Info));
    }

    #[test]
    fn add_positions_map_to_the_apps() {
        assert_eq!(AddAt::from(AddPosition::Next), AddAt::Next);
        assert_eq!(AddAt::from(AddPosition::End), AddAt::End);
    }

    #[test]
    fn bad_json_is_an_invalid_argument() {
        let result: Res<fxmp_app::settings::Settings> = from_json("settings", "{");
        assert!(matches!(result, Err(FxmpError::InvalidArgument { .. })));
    }

    #[test]
    fn enum_ids_are_their_saved_names() {
        use fxmp_app::lookup::Service;
        use fxmp_app::mic::{Answer, MicMode};
        assert_eq!(from_id::<Service>("s", "genius").unwrap(), Service::Genius);
        assert_eq!(from_id::<Service>("s", "none").unwrap(), Service::None);
        assert_eq!(from_id::<MicMode>("m", "ask").unwrap(), MicMode::Ask);
        assert_eq!(from_id::<Answer>("a", "ignore").unwrap(), Answer::Ignore);
        for bad in ["", "Genius", "lastfm\"", "\"x"] {
            assert!(matches!(
                from_id::<Service>("s", bad),
                Err(FxmpError::InvalidArgument { .. })
            ));
        }
    }
}
