//! fxmp's application logic without a user interface: settings, libraries and
//! their connections, the playlist, the player state and scans. A shell (the
//! Tauri app, the native Apple apps) draws it and forwards what the user does.

pub mod connection;
pub mod credentials;
pub mod devdata;
pub mod i18n;
pub mod logfile;
pub mod lookup;
pub mod mic;
pub mod migrate;
pub mod playlist;
pub mod portable;
pub mod provider;
pub mod settings;
pub mod state;
pub mod tray_click;
pub mod writer;

use std::sync::{Mutex, MutexGuard};

/// What the app needs from the shell it runs in (the Tauri app, a native app).
/// Called from background threads.
pub trait Host: Send + Sync + 'static {
    /// Sends an event to the UI: the names and JSON payloads the window listens
    /// for (`now-playing`, `connection-status`, `scan-progress` …).
    fn emit(&self, event: &str, payload: serde_json::Value);
    /// A warning the user must see (a message box that does not block).
    fn alert(&self, text: &str);
}

/// Locks a mutex, carrying on after a panic elsewhere (all state here stays valid).
pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}
