//! [`App`]: the whole app behind one object, for a shell that is not Tauri (the
//! native Apple apps through UniFFI). Each method is the [`api`] function of the
//! same name; they block, so call them off the UI thread. Events reach the UI
//! through the [`Host`].

use std::sync::Arc;

use fxmp_core::{LibraryId, TrackId};

use crate::api::{self, BannedTrack, CmdResult, Genre, LibraryInfo};
use crate::connection::{ConnStatus, StatusPayload};
use crate::playlist::{PlaylistPage, QueueFilter};
use crate::settings::{Library, ServerConfig, Settings};
use crate::state::{AppState, NowPlaying, Platform, PositionPayload, ScanStatus};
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
}
