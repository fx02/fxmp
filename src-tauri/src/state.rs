//! The app's state ([`fxmp_app::state::AppState`]) in the Tauri app: its host
//! (events to the window, message boxes) and where its folders and passwords are.

use std::sync::Arc;

use tauri::{AppHandle, Emitter, Listener, Manager};

pub use fxmp_app::state::*;

/// The Tauri app as the [`fxmp_app::Host`].
pub struct TauriHost(pub AppHandle);

impl fxmp_app::Host for TauriHost {
    fn emit(&self, event: &str, payload: serde_json::Value) {
        // Also heard by the Rust listeners (see `on_now_playing`).
        if let Err(e) = self.0.emit(event, payload) {
            log::warn!("{event}: {e}");
        }
    }

    fn alert(&self, text: &str) {
        use tauri_plugin_dialog::{DialogExt, MessageDialogKind};
        self.0
            .dialog()
            .message(text)
            .title("fxmp")
            .kind(MessageDialogKind::Warning)
            .show(|_| {});
    }

    fn notify(&self, title: &str, body: &str) {
        use tauri_plugin_notification::NotificationExt;
        let shown = self
            .0
            .notification()
            .builder()
            .title(title)
            .body(body)
            .show();
        if let Err(e) = shown {
            log::warn!("notification: {e}");
        }
    }

    fn set_autostart(&self, enabled: bool) -> Result<(), String> {
        crate::autostart::apply(&self.0, enabled, false)
    }

    fn selection_changed(&self) {
        crate::tray::refresh_genres(&self.0);
    }

    fn audio_changed(&self) {
        crate::tray::refresh_audio(&self.0);
    }

    fn language_changed(&self) {
        crate::tray::relabel(&self.0);
    }
}

/// Opens the state (see [`AppState::init`]) and hands it to Tauri.
pub fn init(app: &AppHandle) -> Result<(), Box<dyn std::error::Error>> {
    let dirs = app.clone();
    #[allow(unused_mut)]
    let mut platform = Platform {
        default_dirs: Box::new(move || {
            Ok((dirs.path().app_config_dir()?, dirs.path().app_data_dir()?))
        }),
        credentials: None,
        fixed_dirs: false,
    };
    #[cfg(mobile)]
    {
        let handle = app.clone();
        platform.credentials = Some(Box::new(move |data_dir| {
            Arc::new(crate::mobile::native::KeystoreStore::new(
                &handle,
                data_dir.join("passwords.json"),
            ))
        }));
    }
    let st = AppState::init(Arc::new(TauriHost(app.clone())), platform)?;
    app.manage(st);
    Ok(())
}

/// The state Tauri holds.
pub type Shared = Arc<AppState>;

/// Calls `f` with every `now-playing` update (on the thread that sent it).
pub fn on_now_playing(app: &AppHandle, f: impl Fn(Option<NowPlaying>) + Send + 'static) {
    app.listen_any(NOW_PLAYING_EVENT, move |e| {
        match serde_json::from_str::<Option<NowPlaying>>(e.payload()) {
            Ok(np) => f(np),
            Err(err) => log::warn!("bad {NOW_PLAYING_EVENT} payload: {err}"),
        }
    });
}
