//! "Look up online": opens the search URLs of [`fxmp_app::lookup`] in the default
//! browser. Shared by the window's context menu and the tray.

use fxmp_app::api;
use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

use crate::i18n;
use crate::state::AppState;

pub use fxmp_app::lookup::*;

/// Opens `url` (from [`api::lookup_url`]) in the default browser; nothing when
/// looking up is switched off (`None`).
pub fn open(app: &AppHandle, url: Option<String>) -> Result<(), String> {
    let Some(url) = url else {
        return Ok(());
    };
    app.opener().open_url(&url, None::<&str>).map_err(|e| {
        log::warn!("cannot open the browser: {e}");
        i18n::tf("err.open_browser", &[("error", &e.to_string())])
    })
}

/// Looks the current song up on the default service (tray "Look up current song").
pub fn open_current(app: &AppHandle, st: &AppState) -> Result<(), String> {
    open(app, api::current_lookup_url(st)?)
}
