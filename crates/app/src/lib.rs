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
pub mod playlist;
pub mod portable;
pub mod provider;
pub mod settings;
pub mod tray_click;
pub mod writer;

use std::sync::{Mutex, MutexGuard};

/// Locks a mutex, carrying on after a panic elsewhere (all state here stays valid).
pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}
