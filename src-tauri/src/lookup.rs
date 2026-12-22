//! "Look up online" and "Copy 'Artist – Title'": search URLs on a few music sites,
//! opened in the default browser. Only artist and title are ever sent, and only
//! URLs on the hosts in [`ALLOWED_HOSTS`] (and the project page) are opened.
//! Shared by the window's context menu and the tray.

use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

use crate::i18n;
use crate::state::{lock, AppState};

pub use fxmp_app::lookup::*;


/// Opens the search for `artist` and `title` (just the artist when `title` is
/// `None`) on `service` (the default one from Settings when `None`).
pub fn open(
    app: &AppHandle,
    st: &AppState,
    service: Option<Service>,
    artist: &str,
    title: Option<&str>,
) -> Result<(), String> {
    let service = service.unwrap_or(st.settings.get().lookup_service);
    // "None" as the default: looking up is switched off.
    if service == Service::None {
        return Ok(());
    }
    if artist.trim().is_empty() && title.is_none_or(|t| t.trim().is_empty()) {
        return Err(i18n::t("err.lookup_nothing"));
    }
    let url = match title {
        Some(title) => track_url(service, artist, title),
        None => artist_url(service, artist),
    };
    if !is_allowed(&url) {
        return Err(i18n::t("err.lookup_nothing"));
    }
    app.opener().open_url(&url, None::<&str>).map_err(|e| {
        log::warn!("cannot open the browser: {e}");
        i18n::tf("err.open_browser", &[("error", &e.to_string())])
    })
}

/// Looks the current song up on the default service (tray "Look up current song").
pub fn open_current(app: &AppHandle, st: &AppState) -> Result<(), String> {
    let np = lock(&st.now_playing)
        .clone()
        .ok_or_else(|| i18n::t("err.nothing_playing"))?;
    open(app, st, None, &np.artist, Some(&np.title))
}

/// The current song as "Artist – Title (Year)" (tray "Copy current song").
pub fn current_text(st: &AppState) -> Option<String> {
    lock(&st.now_playing)
        .as_ref()
        .map(|n| song_text(&n.artist, &n.title, n.year))
}
