//! Tauri commands: thin wrappers around [`fxmp_app::api`], plus the ones that need a
//! plugin (dialogs, the browser, the window). Every command body runs on its own
//! plain thread: Tauri runs sync commands on the main thread and async ones on its
//! tokio runtime, and neither may block on SMB, the keychain or long catalog
//! queries.

use std::sync::Mutex;

use fxmp_app::api::{self, CmdResult};
use fxmp_core::genre::known_genre_names;
use fxmp_core::{LibraryId, TrackId};
use tauri::{AppHandle, Manager};

use crate::about;
use crate::connection::{ConnStatus, StatusPayload};
use crate::i18n;
use crate::lookup;
use crate::playlist::{PlaylistFacets, PlaylistPage, QueueFilter};
use crate::settings::{Library, ServerConfig, Settings};
use crate::state::{self, lock, CallQuality, NowPlaying, PositionPayload, ScanStatus};
use api::{
    AddAt, Album, AlbumTrack, BannedTrack, ExportHint, Exported, Genre, GenreMerge, LibraryInfo,
    LookupServiceInfo, SongMatches, UnreadableRow,
};

/// Runs `f` on a new thread and waits for it without blocking the caller's thread.
async fn run<T: Send + 'static>(
    app: AppHandle,
    f: impl FnOnce(&AppHandle, &state::Shared) -> CmdResult<T> + Send + 'static,
) -> CmdResult<T> {
    let (tx, rx) = tokio::sync::oneshot::channel();
    std::thread::Builder::new()
        .name("command".into())
        .spawn(move || {
            let st = app.state::<state::Shared>();
            let _ = tx.send(f(&app, &st));
        })
        .map_err(|e| e.to_string())?;
    rx.await.map_err(|_| i18n::t("err.command"))?
}

/// Runs `f` on a new thread for callers that do not wait for the result (tray, media
/// keys); a failure is logged.
pub fn spawn_action(
    app: &AppHandle,
    what: &'static str,
    f: impl FnOnce(&AppHandle, &state::Shared) -> CmdResult<()> + Send + 'static,
) {
    let app = app.clone();
    let spawned = std::thread::Builder::new()
        .name("action".into())
        .spawn(move || {
            let st = app.state::<state::Shared>();
            if let Err(e) = f(&app, &st) {
                log::warn!("{what}: {e}");
            }
        });
    if let Err(e) = spawned {
        log::warn!("{what}: {e}");
    }
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_settings(app: AppHandle) -> CmdResult<Settings> {
    run(app, |_, st| api::get_settings(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn save_settings(
    app: AppHandle,
    settings: Settings,
    primary_password: Option<String>,
    secondary_password: Option<String>,
) -> CmdResult<()> {
    run(app, move |_, st| {
        api::save_settings(st, settings, primary_password, secondary_password)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn test_folder(app: AppHandle, path: String) -> CmdResult<ConnStatus> {
    run(app, move |_, _| api::test_folder(path)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_libraries(app: AppHandle) -> CmdResult<Vec<LibraryInfo>> {
    run(app, |_, st| api::get_libraries(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn save_library(
    app: AppHandle,
    library: Library,
    primary_password: Option<String>,
    secondary_password: Option<String>,
) -> CmdResult<LibraryInfo> {
    run(app, move |_, st| {
        api::save_library(st, library, primary_password, secondary_password)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_library_enabled(app: AppHandle, id: LibraryId, enabled: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_library_enabled(st, id, enabled)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn remove_library(app: AppHandle, id: LibraryId) -> CmdResult<()> {
    run(app, move |_, st| api::remove_library(st, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn retry_connection(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::retry_connection(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_connection_status(app: AppHandle) -> CmdResult<Option<StatusPayload>> {
    run(app, |_, st| api::get_connection_status(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn cancel_scan(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::cancel_scan(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_scan_status(app: AppHandle) -> CmdResult<ScanStatus> {
    run(app, |_, st| api::get_scan_status(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_genres(app: AppHandle) -> CmdResult<Vec<Genre>> {
    run(app, |_, st| api::get_genres(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn play_genres(app: AppHandle, keys: Vec<String>) -> CmdResult<()> {
    run(app, move |_, st| api::play_genres(st, keys)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn play_album(app: AppHandle, artist: String, album: String) -> CmdResult<()> {
    run(app, move |_, st| api::play_album(st, artist, album)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn toggle_pause(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::toggle_pause(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn next(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::next(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn previous(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::previous(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_position(app: AppHandle) -> CmdResult<Option<PositionPayload>> {
    run(app, |_, st| api::get_position(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_playlist(
    app: AppHandle,
    offset: usize,
    limit: usize,
    filter: Option<QueueFilter>,
) -> CmdResult<PlaylistPage> {
    run(app, move |_, st| {
        api::get_playlist(st, offset, limit, filter)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_facets(app: AppHandle) -> CmdResult<PlaylistFacets> {
    run(app, |_, st| api::playlist_facets(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_jump(app: AppHandle, index: usize, id: TrackId) -> CmdResult<()> {
    run(app, move |_, st| api::playlist_jump(st, index, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_add(app: AppHandle, ids: Vec<TrackId>, at: AddAt) -> CmdResult<usize> {
    run(app, move |_, st| api::playlist_add(st, ids, at)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_add_genres(app: AppHandle, keys: Vec<String>) -> CmdResult<usize> {
    run(app, move |_, st| api::playlist_add_genres(st, keys)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_add_album(
    app: AppHandle,
    artist: String,
    album: String,
    at: AddAt,
) -> CmdResult<usize> {
    run(app, move |_, st| {
        api::playlist_add_album(st, artist, album, at)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_remove(app: AppHandle, index: usize, id: TrackId) -> CmdResult<()> {
    run(app, move |_, st| api::playlist_remove(st, index, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_move(app: AppHandle, from: usize, to: usize, id: TrackId) -> CmdResult<()> {
    run(app, move |_, st| api::playlist_move(st, from, to, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_asks_replace(app: AppHandle) -> CmdResult<bool> {
    run(app, |_, st| Ok(api::playlist_asks_replace(st))).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn play_track(app: AppHandle, id: TrackId) -> CmdResult<()> {
    run(app, move |_, st| api::play_track(st, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_randomize(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::playlist_randomize(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_new(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::playlist_new(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_play_filtered(app: AppHandle, filter: QueueFilter) -> CmdResult<()> {
    run(app, move |_, st| api::playlist_play_filtered(st, filter)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_export_hint(app: AppHandle) -> CmdResult<ExportHint> {
    run(app, |_, st| api::playlist_export_hint(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_album_tracks(
    app: AppHandle,
    artist: String,
    album: String,
) -> CmdResult<Vec<AlbumTrack>> {
    run(app, move |_, st| api::list_album_tracks(st, artist, album)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_lookup_service(app: AppHandle, service: lookup::Service) -> CmdResult<()> {
    run(app, move |_, st| api::set_lookup_service(st, service)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_resume_autoplay(app: AppHandle, on: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_resume_autoplay(st, on)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_close_to_tray(app: AppHandle, on: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_close_to_tray(st, on)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn seek(app: AppHandle, ms: u64) -> CmdResult<()> {
    run(app, move |_, st| api::seek(st, ms)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_volume(app: AppHandle, v: f32) -> CmdResult<()> {
    run(app, move |_, st| api::set_volume(st, v)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_devices(app: AppHandle) -> CmdResult<Vec<String>> {
    run(app, |_, _| api::list_devices()).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_device(app: AppHandle, name: Option<String>) -> CmdResult<()> {
    run(app, move |_, st| api::set_device(st, name)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_crossfade(app: AppHandle, enabled: bool, secs: u8) -> CmdResult<()> {
    run(app, move |_, st| api::set_crossfade(st, enabled, secs)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_normalize(app: AppHandle, b: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_normalize(st, b)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_fill_speakers(app: AppHandle, b: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_fill_speakers(st, b)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_restore_rate(app: AppHandle, b: bool) -> CmdResult<()> {
    run(app, move |_, st| api::set_restore_rate(st, b)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn ban_current(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::ban_current(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_banned(app: AppHandle) -> CmdResult<Vec<BannedTrack>> {
    run(app, |_, st| api::list_banned(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn unban(app: AppHandle, id: TrackId) -> CmdResult<()> {
    run(app, move |_, st| api::unban(st, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_language(app: AppHandle, lang: String) -> CmdResult<()> {
    run(app, move |_, st| api::set_language(st, lang)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn merge_genre(app: AppHandle, from_key: String, into_display: String) -> CmdResult<()> {
    run(app, move |_, st| {
        api::merge_genre(st, from_key, into_display)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_merges(app: AppHandle) -> CmdResult<Vec<GenreMerge>> {
    run(app, |_, st| api::list_merges(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn unmerge_genre(app: AppHandle, from_key: String) -> CmdResult<()> {
    run(app, move |_, st| api::unmerge_genre(st, from_key)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_artists(app: AppHandle) -> CmdResult<Vec<String>> {
    run(app, |_, st| api::list_artists(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn search_songs(app: AppHandle, text: String) -> CmdResult<SongMatches> {
    run(app, move |_, st| api::search_songs(st, &text)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn get_call_quality(app: AppHandle) -> CmdResult<Option<CallQuality>> {
    run(app, |_, st| api::get_call_quality(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_albums(app: AppHandle, artist: String) -> CmdResult<Vec<Album>> {
    run(app, move |_, st| api::list_albums(st, artist)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_unreadable(app: AppHandle) -> CmdResult<Vec<UnreadableRow>> {
    run(app, |_, st| api::list_unreadable(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn unreadable_count(app: AppHandle) -> CmdResult<usize> {
    run(app, |_, st| api::unreadable_count(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn retry_unreadable(app: AppHandle, id: Option<TrackId>) -> CmdResult<()> {
    run(app, move |_, st| api::retry_unreadable(st, id)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn reset_settings(app: AppHandle, forget_servers: bool) -> CmdResult<Settings> {
    run(app, move |_, st| api::reset_settings(st, forget_servers)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn clear_library(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::clear_library(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn now_playing(app: AppHandle) -> CmdResult<Option<NowPlaying>> {
    run(app, |_, st| api::now_playing(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn test_connection(
    app: AppHandle,
    library: Option<LibraryId>,
    which: String,
    server: Option<ServerConfig>,
    password: Option<String>,
) -> CmdResult<ConnStatus> {
    run(app, move |_, st| {
        api::test_connection(st, library, which, server, password)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn start_scan(app: AppHandle) -> CmdResult<()> {
    run(app, |_, st| api::start_scan(st)).await
}

/// Android: whether music on the phone can be read (asks for the permission if not).
#[tauri::command(rename_all = "snake_case")]
pub async fn music_permission(app: AppHandle) -> CmdResult<bool> {
    #[cfg(mobile)]
    return run(app, |app, _| crate::mobile::native::music_permission(app)).await;
    #[cfg(desktop)]
    {
        let _ = app;
        Ok(true)
    }
}

/// "Choose folder…": the system's folder picker; `None` when cancelled.
#[tauri::command(rename_all = "snake_case")]
pub async fn pick_folder(app: AppHandle, start: Option<String>) -> CmdResult<Option<String>> {
    #[cfg(mobile)]
    {
        let _ = start;
        run(app, |app, _| crate::mobile::native::pick_folder(app)).await
    }
    #[cfg(desktop)]
    {
        use tauri_plugin_dialog::DialogExt;
        run(app, move |app, _| {
            let mut dialog = app
                .dialog()
                .file()
                .set_title(i18n::t("libraries.choose_folder_title"));
            if let Some(dir) = start.filter(|d| std::path::Path::new(d).is_dir()) {
                dialog = dialog.set_directory(dir);
            }
            // Blocks this command thread only; the dialog itself runs on the main thread.
            let Some(chosen) = dialog.blocking_pick_folder() else {
                return Ok(None);
            };
            let path = chosen
                .into_path()
                .map_err(|e| i18n::tf("err.folder", &[("error", &e.to_string())]))?;
            Ok(Some(path.display().to_string()))
        })
        .await
    }
}

/// Asks where to save the playlist (the system's save dialog, suggesting
/// `file_name` in the mounted music folder when there is one), then saves it as
/// in [`api::export_to`]. `None` when the dialog was cancelled.
#[tauri::command(rename_all = "snake_case")]
pub async fn playlist_export_save(
    app: AppHandle,
    file_name: String,
    filter: Option<QueueFilter>,
) -> CmdResult<Option<Exported>> {
    use tauri_plugin_dialog::DialogExt;
    run(app, move |app, st| {
        let server = st.settings.get().primary;
        let mut dialog = app
            .dialog()
            .file()
            .set_title(i18n::t("playlist.export_title"))
            .set_file_name(&file_name)
            .add_filter("M3U8", &["m3u8"]);
        if let Some(dir) = api::default_export_dir(&server) {
            dialog = dialog.set_directory(dir);
        }
        // Blocks this command thread only; the dialog itself runs on the main thread.
        let Some(chosen) = dialog.blocking_save_file() else {
            return Ok(None);
        };
        let path = chosen
            .into_path()
            .map_err(|e| i18n::tf("err.export", &[("error", &e.to_string())]))?;
        api::export_to(st, path, filter.as_ref()).map(Some)
    })
    .await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn lookup_services() -> Vec<LookupServiceInfo> {
    api::lookup_services()
}

/// Opens the search for a track on `service` (the default one when `None`). Only
/// artist and title leave the app.
#[tauri::command(rename_all = "snake_case")]
pub async fn lookup_track(
    app: AppHandle,
    service: Option<lookup::Service>,
    artist: String,
    title: String,
) -> CmdResult<()> {
    run(app, move |app, st| {
        lookup::open(app, api::lookup_url(st, service, &artist, Some(&title))?)
    })
    .await
}

/// Opens the search for an artist on the default service.
#[tauri::command(rename_all = "snake_case")]
pub async fn lookup_artist(app: AppHandle, artist: String) -> CmdResult<()> {
    run(app, move |app, st| {
        lookup::open(app, api::lookup_url(st, None, &artist, None)?)
    })
    .await
}

/// Looks the current song up on the default service (a click on the now-playing
/// title; the tray uses [`lookup::open_current`] too).
#[tauri::command(rename_all = "snake_case")]
pub async fn lookup_current(app: AppHandle) -> CmdResult<()> {
    run(app, |app, st| lookup::open_current(app, st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn current_song_text(app: AppHandle) -> CmdResult<Option<String>> {
    run(app, |_, st| api::current_song_text(st)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn set_mic(
    app: AppHandle,
    mode: crate::mic::MicMode,
    level: u8,
    apps: String,
) -> CmdResult<()> {
    run(app, move |_, st| api::set_mic(st, mode, level, apps)).await
}

#[tauri::command(rename_all = "snake_case")]
pub async fn mic_respond(app: AppHandle, answer: crate::mic::Answer) -> CmdResult<()> {
    run(app, move |_, st| api::mic_respond(st, answer)).await
}

/// The window's size before it became the mini player, to go back to.
static FULL_SIZE: Mutex<Option<tauri::LogicalSize<f64>>> = Mutex::new(None);
/// The full window's size when none was remembered (as in `tauri.conf.json`).
const FULL_DEFAULT: tauri::LogicalSize<f64> = tauri::LogicalSize::new(540.0, 640.0);
const FULL_MIN: tauri::LogicalSize<f64> = tauri::LogicalSize::new(320.0, 360.0);

/// The mini player on or off: the window shrinks to the now-playing bar,
/// `height` px high (measured by the page), or goes back to its earlier size.
#[tauri::command(rename_all = "snake_case")]
pub async fn set_mini(
    app: AppHandle,
    window: tauri::Window,
    on: bool,
    height: f64,
) -> CmdResult<()> {
    run(app, move |_, st| {
        api::set_mini(st, on)?;
        let scale = window.scale_factor().unwrap_or(1.0);
        let current = window.inner_size().ok().map(|s| s.to_logical::<f64>(scale));
        let width = current.map_or(FULL_DEFAULT.width, |s| s.width);
        let result = if on {
            let mut full = lock(&FULL_SIZE);
            // Already mini (a restart, the page reloaded): keep the full size.
            if full.is_none() && current.is_some_and(|s| s.height > height + 1.0) {
                *full = current;
            }
            let mini = tauri::LogicalSize::new(width, height.clamp(60.0, 400.0));
            window
                .set_min_size(Some(tauri::LogicalSize::new(FULL_MIN.width, mini.height)))
                .and_then(|_| {
                    window.set_max_size(Some(tauri::LogicalSize::new(4000.0, mini.height)))
                })
                .and_then(|_| window.set_size(mini))
        } else {
            let full = lock(&FULL_SIZE).take().unwrap_or(FULL_DEFAULT);
            window
                .set_max_size(None::<tauri::LogicalSize<f64>>)
                .and_then(|_| window.set_min_size(Some(FULL_MIN)))
                .and_then(|_| window.set_size(tauri::LogicalSize::new(width, full.height)))
        };
        result.map_err(|e| e.to_string())?;
        Ok(())
    })
    .await
}

/// Name, version, commit and build date for "About".
#[tauri::command(rename_all = "snake_case")]
pub async fn app_about(app: AppHandle) -> about::About {
    about::about(&app)
}

/// "Memory 62 MB · CPU 1.3%" now, for "About" (the share since the last call).
#[tauri::command(rename_all = "snake_case")]
pub async fn app_usage() -> Option<String> {
    fxmp_app::usage::text()
}

/// Opens the project page on GitHub (the only URL besides the lookup sites).
#[tauri::command(rename_all = "snake_case")]
pub async fn open_project_page(app: AppHandle) -> CmdResult<()> {
    run(app, |app, _| about::open_project_page(app)).await
}

/// Opens macOS's Local Network privacy settings, where fxmp must be allowed to
/// reach servers on the local network. Elsewhere it does nothing.
#[tauri::command(rename_all = "snake_case")]
pub async fn open_local_network_settings(app: AppHandle) -> CmdResult<()> {
    #[cfg(target_os = "macos")]
    {
        use tauri_plugin_opener::OpenerExt;
        app.opener()
            .open_url(
                "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork",
                None::<&str>,
            )
            .map_err(|e| e.to_string())?;
    }
    #[cfg(not(target_os = "macos"))]
    let _ = app;
    Ok(())
}

/// The UI texts of `lang` (English filling gaps), from `ui/locales`.
#[tauri::command(rename_all = "snake_case")]
pub async fn get_locale(lang: String) -> &'static serde_json::Map<String, serde_json::Value> {
    i18n::locale(&lang)
}

#[tauri::command(rename_all = "snake_case")]
pub async fn list_languages() -> Vec<i18n::Language> {
    i18n::languages()
}

/// Display names of all known genres: the choices for "Merge into…".
#[tauri::command(rename_all = "snake_case")]
pub async fn known_genres() -> Vec<String> {
    known_genre_names()
}
