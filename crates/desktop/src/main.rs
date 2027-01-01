//! fxmp for Windows without a web view: a Slint window over `fxmp_app`.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

#[cfg(debug_assertions)]
mod debug_script;
mod look;
mod platform;
mod playlist_model;
mod shell;
mod texts;
mod view;
mod visual;
#[cfg(windows)]
mod windows;

slint::include_modules!();

use std::path::PathBuf;
use std::sync::Arc;

use fxmp_app::login_item::is_autostart_launch;
use fxmp_app::state::Platform;
use fxmp_app::{devdata, i18n, logfile, portable, App, Host};

/// Default log filter (`RUST_LOG` overrides it), as in the Tauri app.
const LOG_FILTER: &str = "info,smb=warn";
const FULL: (f32, f32) = (540.0, 640.0);

struct WindowHost;

impl Host for WindowHost {
    fn emit(&self, event: &str, payload: serde_json::Value) {
        let event = event.to_string();
        view::later(move |v| v.event(&event, payload));
    }

    fn alert(&self, text: &str) {
        let text = text.to_string();
        view::later(move |v| v.say(&text));
    }

    fn notify(&self, title: &str, body: &str) {
        platform::notify(title, body);
    }

    #[cfg(windows)]
    fn set_autostart(&self, enabled: bool) -> Result<(), String> {
        windows::set_autostart(enabled, false)
    }

    #[cfg(not(windows))]
    fn set_autostart(&self, _enabled: bool) -> Result<(), String> {
        Ok(())
    }

    fn selection_changed(&self) {
        view::later(|_| shell::refresh_genres());
    }

    fn audio_changed(&self) {
        view::later(|v| {
            v.event("audio-changed", serde_json::Value::Null);
            shell::refresh_audio();
        });
    }

    fn language_changed(&self) {
        view::later(|v| {
            v.relabel();
            shell::relabel();
        });
    }
}

/// The folders of the Tauri app, so both use the same settings and library.
fn default_dirs() -> Result<(PathBuf, PathBuf), Box<dyn std::error::Error>> {
    let base = std::env::var_os("APPDATA").ok_or("APPDATA is not set")?;
    let dir = PathBuf::from(base).join("hr.pvt.fxmp");
    Ok((dir.clone(), dir))
}

fn log_dir() -> Option<PathBuf> {
    devdata::current()
        .or_else(portable::current)
        .map(|d| d.join("logs"))
        .or_else(|| {
            Some(
                PathBuf::from(std::env::var_os("LOCALAPPDATA")?)
                    .join("hr.pvt.fxmp")
                    .join("logs"),
            )
        })
}

/// The mini player is the player alone, in a window of its height.
pub fn fit_window(ui: &MainWindow, mini: bool) {
    let window = ui.window();
    let width = window.size().to_logical(window.scale_factor()).width;
    let height = if mini { ui.get_head_height() } else { FULL.1 };
    window.set_size(slint::LogicalSize::new(width, height));
}

/// A release build has no console: why it ends is logged and shown.
fn main() {
    if let Err(e) = run() {
        log::error!("fxmp ends: {e}");
        rfd::MessageDialog::new()
            .set_level(rfd::MessageLevel::Error)
            .set_title("fxmp")
            .set_description(i18n::tf("err.start", &[("error", &e.to_string())]))
            .show();
        std::process::exit(1);
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let log_sink = logfile::LogSink::default();
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or(LOG_FILTER))
        .target(env_logger::Target::Pipe(Box::new(log_sink.clone())))
        .init();
    logfile::log_panics();
    if let Some(dir) = log_dir() {
        match log_sink.attach(&dir) {
            Ok(path) => log::info!("fxmp {} log: {}", env!("CARGO_PKG_VERSION"), path.display()),
            Err(e) => log::warn!("no log file: {e}"),
        }
    }
    // A debug build with its own data runs beside the installed app.
    #[cfg(windows)]
    if devdata::current().is_none() && windows::hand_over() {
        return Ok(());
    }
    let ui = MainWindow::new()?;
    let platform = Platform {
        default_dirs: Box::new(default_dirs),
        credentials: None,
        fixed_dirs: false,
        sinks: None,
    };
    let app = Arc::new(App::start(Arc::new(WindowHost), platform)?);
    let view = view::View::attach(ui, app.clone());
    fit_window(&view.ui, view.ui.get_mini());
    #[cfg(debug_assertions)]
    debug_script::start();
    let settings = app.settings();
    // Only when it is on: a portable copy with it off leaves the installed app's entry.
    #[cfg(windows)]
    if settings.autostart {
        if let Err(e) = windows::set_autostart(true, true) {
            log::warn!("start at login: {e}");
        }
    }
    let closing = app.clone();
    view.ui.window().on_close_requested(move || {
        // The music goes on in the tray, unless that is switched off.
        view::later(|v| v.close_visual());
        if !closing.settings().close_to_tray {
            let _ = slint::quit_event_loop();
        }
        slint::CloseRequestResponse::HideWindow
    });
    // At login the app stays in the tray, unless a server still has to be set up.
    let configured = !settings.primary.username.trim().is_empty() || !settings.libraries.is_empty();
    if !(configured && is_autostart_launch(std::env::args())) {
        view.ui.show()?;
    }
    let tray = app.clone();
    // The icon needs the running event loop.
    view::later(move |v| {
        #[cfg(windows)]
        let window = windows::message_window();
        #[cfg(not(windows))]
        let window = None;
        // On the Mac only on request: it would take the media keys.
        if cfg!(windows) || std::env::var_os("FXMP_NATIVE_SHELL").is_some() {
            if let Err(e) = shell::init(v, &tray, window) {
                log::error!("no tray icon: {e}");
                // Without it a hidden window could not be opened.
                shell::show_window(v);
            }
        }
    });
    slint::run_event_loop_until_quit()?;
    shell::remove();
    app.shutdown();
    Ok(())
}
