//! [`App`]: the whole app behind one object, for a shell that is not Tauri (the
//! native Apple apps through UniFFI). Each method is the [`api`] function of the
//! same name; they block, so call them off the UI thread. Events reach the UI
//! through the [`Host`].

use std::sync::Arc;

use fxmp_core::audio::visual::Visual;
use fxmp_core::{LibraryId, TrackId};

use crate::api::{
    self, AddAt, Album, AlbumTrack, BannedTrack, CmdResult, ExportHint, Exported, Genre,
    GenreMerge, LibraryInfo, LookupServiceInfo, SongMatches, UnreadableRow,
};
use crate::connection::{ConnStatus, StatusPayload};
use crate::lookup::Service;
use crate::mic::{Answer, MicMode};
use crate::playlist::{PlaylistFacets, PlaylistPage, QueueFilter};
use crate::settings::{Library, ServerConfig, Settings};
use crate::state::{AppState, CallQuality, NowPlaying, Platform, PositionPayload, ScanStatus};
use crate::Host;

/// The running app: settings, libraries, the player, the playlist and scans.
pub struct App {
    state: Arc<AppState>,
}

impl App {
    /// Opens settings, catalog and player, starts the background work (the
    /// connection monitor, the first scan, the microphone watch) and reports to
    /// `host`.
    pub fn start(host: Arc<dyn Host>, platform: Platform) -> Result<App, String> {
        let state = AppState::init(host, platform).map_err(|e| e.to_string())?;
        crate::mic::start(state.clone());
        crate::rate_restore::start(state.clone());
        Ok(App { state })
    }

    /// The state, for what this object does not offer.
    pub fn state(&self) -> &Arc<AppState> {
        &self.state
    }

    /// Saves the playlist and the settings (on quit).
    pub fn shutdown(&self) {
        self.state.save_playlist_now();
        if let Err(e) = self.state.settings.flush() {
            log::warn!("cannot save settings on exit: {e}");
        }
    }

    /// Where the catalog is, and what belongs to this device alone (`look.json`).
    pub fn data_dir(&self) -> &std::path::Path {
        self.state
            .catalog_path
            .parent()
            .unwrap_or(std::path::Path::new("."))
    }

    pub fn settings(&self) -> Settings {
        self.state.settings.get()
    }

    pub fn save_settings(
        &self,
        settings: Settings,
        primary_password: Option<String>,
        secondary_password: Option<String>,
    ) -> CmdResult<()> {
        api::save_settings(&self.state, settings, primary_password, secondary_password)
    }

    pub fn libraries(&self) -> CmdResult<Vec<LibraryInfo>> {
        api::get_libraries(&self.state)
    }

    /// Adds (id 0) or changes a library.
    pub fn save_library(
        &self,
        library: Library,
        primary_password: Option<String>,
        secondary_password: Option<String>,
    ) -> CmdResult<LibraryInfo> {
        api::save_library(&self.state, library, primary_password, secondary_password)
    }

    pub fn set_library_enabled(&self, id: LibraryId, enabled: bool) -> CmdResult<()> {
        api::set_library_enabled(&self.state, id, enabled)
    }

    pub fn remove_library(&self, id: LibraryId) -> CmdResult<()> {
        api::remove_library(&self.state, id)
    }

    pub fn test_connection(
        &self,
        library: Option<LibraryId>,
        which: String,
        server: Option<ServerConfig>,
        password: Option<String>,
    ) -> CmdResult<ConnStatus> {
        api::test_connection(&self.state, library, which, server, password)
    }

    pub fn retry_connection(&self) -> CmdResult<()> {
        api::retry_connection(&self.state)
    }

    /// The computer woke from sleep: the connections are checked again (while
    /// they work nothing else checks them until a track fails).
    pub fn system_woke(&self) {
        self.state.wake_monitor();
    }

    /// Listens to the player for a visualization, until it is dropped.
    pub fn visual(&self) -> Visual {
        Visual::new(self.state.player.tap())
    }

    pub fn connection_status(&self) -> CmdResult<Option<StatusPayload>> {
        api::get_connection_status(&self.state)
    }

    pub fn genres(&self) -> CmdResult<Vec<Genre>> {
        api::get_genres(&self.state)
    }

    /// Shuffles the genres `keys` (empty: everything) into the playlist and plays it.
    pub fn play_genres(&self, keys: Vec<String>) -> CmdResult<()> {
        api::play_genres(&self.state, keys)
    }

    pub fn toggle_pause(&self) -> CmdResult<()> {
        api::toggle_pause(&self.state)
    }

    pub fn next(&self) -> CmdResult<()> {
        api::next(&self.state)
    }

    pub fn previous(&self) -> CmdResult<()> {
        api::previous(&self.state)
    }

    pub fn seek(&self, ms: u64) -> CmdResult<()> {
        api::seek(&self.state, ms)
    }

    pub fn set_volume(&self, volume: f32) -> CmdResult<()> {
        api::set_volume(&self.state, volume)
    }

    pub fn now_playing(&self) -> CmdResult<Option<NowPlaying>> {
        api::now_playing(&self.state)
    }

    pub fn position(&self) -> CmdResult<Option<PositionPayload>> {
        api::get_position(&self.state)
    }

    pub fn playlist(
        &self,
        offset: usize,
        limit: usize,
        filter: Option<QueueFilter>,
    ) -> CmdResult<PlaylistPage> {
        api::get_playlist(&self.state, offset, limit, filter)
    }

    pub fn playlist_asks_replace(&self) -> bool {
        api::playlist_asks_replace(&self.state)
    }

    pub fn play_track(&self, id: TrackId) -> CmdResult<()> {
        api::play_track(&self.state, id)
    }

    pub fn playlist_randomize(&self) -> CmdResult<()> {
        api::playlist_randomize(&self.state)
    }

    pub fn playlist_remove(&self, index: usize, id: TrackId) -> CmdResult<()> {
        api::playlist_remove(&self.state, index, id)
    }

    pub fn start_scan(&self) -> CmdResult<()> {
        api::start_scan(&self.state)
    }

    pub fn cancel_scan(&self) -> CmdResult<()> {
        api::cancel_scan(&self.state)
    }

    pub fn scan_status(&self) -> CmdResult<ScanStatus> {
        api::get_scan_status(&self.state)
    }

    pub fn ban_current(&self) -> CmdResult<()> {
        api::ban_current(&self.state)
    }

    pub fn banned(&self) -> CmdResult<Vec<BannedTrack>> {
        api::list_banned(&self.state)
    }

    pub fn unban(&self, id: TrackId) -> CmdResult<()> {
        api::unban(&self.state, id)
    }

    /// Switches the language of the core's texts (errors, scan reasons) and
    /// saves it.
    pub fn set_language(&self, lang: String) -> CmdResult<()> {
        api::set_language(&self.state, lang)
    }

    /// "Test" for a local folder: "ok", or "missing".
    pub fn test_folder(&self, path: String) -> CmdResult<ConnStatus> {
        api::test_folder(path)
    }

    /// Adds the genres' tracks to the playing playlist; returns how many.
    pub fn playlist_add_genres(&self, keys: Vec<String>) -> CmdResult<usize> {
        api::playlist_add_genres(&self.state, keys)
    }

    /// Moves the entry at `from` (track `id`) to `to`.
    pub fn playlist_move(&self, from: usize, to: usize, id: TrackId) -> CmdResult<()> {
        api::playlist_move(&self.state, from, to, id)
    }

    /// Plays the entry at `index` (track `id`) now.
    pub fn playlist_jump(&self, index: usize, id: TrackId) -> CmdResult<()> {
        api::playlist_jump(&self.state, index, id)
    }

    /// A new empty playlist (the playing track plays on).
    pub fn playlist_new(&self) -> CmdResult<()> {
        api::playlist_new(&self.state)
    }

    /// Suggestions for the export dialog.
    pub fn playlist_export_hint(&self) -> CmdResult<ExportHint> {
        api::playlist_export_hint(&self.state)
    }

    /// Writes the playlist (what `filter` leaves of it) as `.m3u8` to `path`.
    pub fn playlist_export(
        &self,
        path: std::path::PathBuf,
        filter: Option<QueueFilter>,
    ) -> CmdResult<Exported> {
        api::export_to(&self.state, path, filter.as_ref())
    }

    /// The output devices' names.
    pub fn devices(&self) -> CmdResult<Vec<String>> {
        api::list_devices()
    }

    /// `None`: the system's default output.
    pub fn set_device(&self, name: Option<String>) -> CmdResult<()> {
        api::set_device(&self.state, name)
    }

    pub fn set_crossfade(&self, enabled: bool, secs: u8) -> CmdResult<()> {
        api::set_crossfade(&self.state, enabled, secs)
    }

    pub fn set_normalize(&self, on: bool) -> CmdResult<()> {
        api::set_normalize(&self.state, on)
    }

    pub fn set_fill_speakers(&self, on: bool) -> CmdResult<()> {
        api::set_fill_speakers(&self.state, on)
    }

    pub fn set_resume_autoplay(&self, on: bool) -> CmdResult<()> {
        api::set_resume_autoplay(&self.state, on)
    }

    pub fn set_close_to_tray(&self, on: bool) -> CmdResult<()> {
        api::set_close_to_tray(&self.state, on)
    }

    pub fn set_notify(&self, on: bool) -> CmdResult<()> {
        api::set_notify(&self.state, on)
    }

    pub fn set_mini(&self, on: bool) -> CmdResult<()> {
        api::set_mini(&self.state, on)
    }

    /// Switches the login item through the host, then saves the setting.
    pub fn set_autostart(&self, on: bool) -> CmdResult<()> {
        api::set_autostart(&self.state, on)
    }

    /// The genres and years in the playlist, for its filters.
    pub fn playlist_facets(&self) -> CmdResult<PlaylistFacets> {
        api::playlist_facets(&self.state)
    }

    /// "Play filtered": a new shuffled playlist of what `filter` leaves of this one.
    pub fn playlist_play_filtered(&self, filter: QueueFilter) -> CmdResult<()> {
        api::playlist_play_filtered(&self.state, filter)
    }

    /// Adds tracks by hand ("Play next" or "Add to end"); returns how many.
    pub fn playlist_add(&self, ids: Vec<TrackId>, at: AddAt) -> CmdResult<usize> {
        api::playlist_add(&self.state, ids, at)
    }

    /// Adds an album's tracks in order ("Play next" or "Add to end"); returns how many.
    pub fn playlist_add_album(&self, artist: String, album: String, at: AddAt) -> CmdResult<usize> {
        api::playlist_add_album(&self.state, artist, album, at)
    }

    /// Plays an album in its order.
    pub fn play_album(&self, artist: String, album: String) -> CmdResult<()> {
        api::play_album(&self.state, artist, album)
    }

    /// The artists of the library, sorted.
    pub fn artists(&self) -> CmdResult<Vec<String>> {
        api::list_artists(&self.state)
    }

    /// An artist's albums.
    pub fn albums(&self, artist: String) -> CmdResult<Vec<Album>> {
        api::list_albums(&self.state, artist)
    }

    /// An album's tracks in order.
    pub fn album_tracks(&self, artist: String, album: String) -> CmdResult<Vec<AlbumTrack>> {
        api::list_album_tracks(&self.state, artist, album)
    }

    /// The songs of the whole library that match `text`.
    pub fn search_songs(&self, text: &str) -> CmdResult<SongMatches> {
        api::search_songs(&self.state, text)
    }

    /// The output device at a call's sample rate, if it is.
    pub fn call_quality(&self) -> CmdResult<Option<CallQuality>> {
        api::get_call_quality(&self.state)
    }

    /// The display names of all known genres: the choices for "Merge into…".
    pub fn known_genres(&self) -> Vec<String> {
        fxmp_core::genre::known_genre_names()
    }

    /// Merges genre `from_key` into the known genre `into_display`.
    pub fn merge_genre(&self, from_key: String, into_display: String) -> CmdResult<()> {
        api::merge_genre(&self.state, from_key, into_display)
    }

    pub fn merges(&self) -> CmdResult<Vec<GenreMerge>> {
        api::list_merges(&self.state)
    }

    pub fn unmerge_genre(&self, from_key: String) -> CmdResult<()> {
        api::unmerge_genre(&self.state, from_key)
    }

    /// The files that could not be played or read.
    pub fn unreadable(&self) -> CmdResult<Vec<UnreadableRow>> {
        api::list_unreadable(&self.state)
    }

    pub fn unreadable_count(&self) -> CmdResult<usize> {
        api::unreadable_count(&self.state)
    }

    /// Lets an unreadable track (`id`), or all of them, play again.
    pub fn retry_unreadable(&self, id: Option<TrackId>) -> CmdResult<()> {
        api::retry_unreadable(&self.state, id)
    }

    /// "Reset settings to defaults"; with `forget_servers` also the servers and
    /// their passwords. Returns the new settings.
    pub fn reset_settings(&self, forget_servers: bool) -> CmdResult<Settings> {
        api::reset_settings(&self.state, forget_servers)
    }

    /// "Clear library": every track, merge, ban and failure is removed.
    pub fn clear_library(&self) -> CmdResult<()> {
        api::clear_library(&self.state)
    }

    /// "Restore the headset's sample rate after calls" (macOS).
    pub fn set_restore_rate(&self, on: bool) -> CmdResult<()> {
        api::set_restore_rate(&self.state, on)
    }

    /// The current song as "Artist – Title (Year)", for copying; `None` when
    /// nothing is loaded.
    pub fn current_song_text(&self) -> CmdResult<Option<String>> {
        api::current_song_text(&self.state)
    }

    /// "While the microphone is in use": what happens, the lowered volume (in %)
    /// and the apps that count (Windows; blank: any).
    pub fn set_mic(&self, mode: MicMode, level: u8, apps: String) -> CmdResult<()> {
        api::set_mic(&self.state, mode, level, apps)
    }

    /// The answer to the "Microphone in use" question (`mic-ask`).
    pub fn mic_respond(&self, answer: Answer) -> CmdResult<()> {
        api::mic_respond(&self.state, answer)
    }

    /// "Default lookup service".
    pub fn set_lookup_service(&self, service: Service) -> CmdResult<()> {
        api::set_lookup_service(&self.state, service)
    }

    /// The lookup sites, in menu order.
    pub fn lookup_services(&self) -> Vec<LookupServiceInfo> {
        api::lookup_services()
    }

    /// The search URL for `artist` and `title` (the artist alone without a
    /// title) on `service` (the default one when `None`); `None` when looking up
    /// is switched off.
    pub fn lookup_url(
        &self,
        service: Option<Service>,
        artist: &str,
        title: Option<&str>,
    ) -> CmdResult<Option<String>> {
        api::lookup_url(&self.state, service, artist, title)
    }

    /// The search URL for the current song on the default service.
    pub fn current_lookup_url(&self) -> CmdResult<Option<String>> {
        api::current_lookup_url(&self.state)
    }
}
