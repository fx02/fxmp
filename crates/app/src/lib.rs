//! fxmp's application logic without a user interface: settings, libraries and
//! their connections, the playlist, the player state and scans. A shell (the
//! Tauri app, the native Apple apps) draws it and forwards what the user does.

pub mod api;
mod app;
pub mod connection;
pub mod credentials;
pub mod devdata;
pub mod i18n;
pub mod logfile;
pub mod login_item;
pub mod lookup;
pub mod mic;
pub mod migrate;
pub mod notification;
pub mod playlist;
pub mod portable;
pub mod provider;
pub mod rate_restore;
pub mod settings;
pub mod state;
pub mod tray_click;
pub mod tray_menu;
pub mod usage;
pub mod weblook;
pub mod writer;

pub use fxmp_core::audio::visual;

pub use app::App;

use std::sync::{Mutex, MutexGuard};

/// What the app needs from the shell it runs in (the Tauri app, a native app).
/// Called from background threads.
pub trait Host: Send + Sync + 'static {
    /// Sends an event to the UI: the names and JSON payloads the window listens
    /// for (`now-playing`, `connection-status`, `scan-progress` …).
    fn emit(&self, event: &str, payload: serde_json::Value);
    /// A warning the user must see (a message box that does not block).
    fn alert(&self, text: &str);
    /// A system notification.
    fn notify(&self, title: &str, body: &str);
    /// Switches starting at login on or off; the error is logged by the caller.
    fn set_autostart(&self, enabled: bool) -> Result<(), String>;
    /// The last genre selection changed (a menu listing it follows).
    fn selection_changed(&self) {}
    /// The volume or the output device changed (a menu showing them follows).
    fn audio_changed(&self) {}
    /// The app's language changed (texts the shell keeps follow).
    fn language_changed(&self) {}
}

/// Locks a mutex, carrying on after a panic elsewhere (all state here stays valid).
pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}
