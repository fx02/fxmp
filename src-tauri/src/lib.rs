mod about;
#[cfg(desktop)]
mod autostart;
mod commands;
mod lookup;
#[cfg(desktop)]
mod media;
mod mic;
#[cfg(mobile)]
mod mobile;
#[cfg(mobile)]
use mobile::{autostart, media, tray};
mod state;
#[cfg(desktop)]
mod tray;
mod visual;

#[cfg(desktop)]
use fxmp_app::tray_click;
use fxmp_app::{connection, devdata, i18n, logfile, playlist, portable, settings};
use tauri::Manager;
#[cfg(desktop)]
use tauri::WindowEvent;

/// Default log filter (`RUST_LOG` overrides it). The `smb` crate is noisy at info.
const LOG_FILTER: &str = "info,smb=warn";

/// The app: `main` on desktop, the entry point Android calls on mobile.
#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let log_sink = logfile::LogSink::default();
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or(LOG_FILTER))
        .target(env_logger::Target::Pipe(Box::new(log_sink.clone())))
        .init();
    logfile::log_panics();
    #[allow(unused_mut)]
    let mut builder = tauri::Builder::default();
    // First, so a second launch exits before anything else starts. A debug build
    // with its own data folder runs beside the installed app instead of handing
    // over to it.
    #[cfg(desktop)]
    if devdata::current().is_none() {
        builder = builder.plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            if !autostart::is_autostart_launch(&args) {
                tray::show_main_window(app);
            }
        }));
    }
    #[cfg(desktop)]
    {
        builder = builder.plugin(autostart::plugin());
    }
    #[allow(unused_mut)]
    let mut app = builder
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .setup(move |app| {
            // Before the state: the password store needs it.
            #[cfg(mobile)]
            app.handle().plugin(mobile::native::plugin())?;
            let log_dir = match devdata::current().or_else(portable::current) {
                Some(dir) => Ok(dir.join("logs")),
                None => app.path().app_log_dir(),
            };
            match log_dir
                .map_err(|e| e.to_string())
                .and_then(|d| log_sink.attach(&d).map_err(|e| e.to_string()))
            {
                Ok(path) => {
                    log::info!("fxmp {} log: {}", env!("CARGO_PKG_VERSION"), path.display())
                }
                Err(e) => log::warn!("no log file: {e}"),
            }
            // In the Dock and the menu bar: the Dock icon opens the window, Cmd+Q
            // quits (the default app menu), the tray icon stays.
            #[cfg(target_os = "macos")]
            if !debug_edge() {
                app.set_activation_policy(tauri::ActivationPolicy::Regular);
            }
            let handle = app.handle();
            state::init(handle)?;
            tray::init(handle)?;
            media::init(handle);
            mic::start(handle.state::<state::Shared>().inner().clone());
            fxmp_app::rate_restore::start(handle.state::<state::Shared>().inner().clone());
            let st = handle.state::<state::Shared>();
            let settings = st.settings.get();
            if let Err(e) = autostart::apply(handle, settings.autostart, true) {
                log::warn!("start at login: {e}");
            }
            // The window starts hidden: a start at login stays in the menu bar unless
            // the server still has to be set up.
            let configured =
                !settings.primary.username.trim().is_empty() || !settings.libraries.is_empty();
            let hidden = configured && autostart::is_autostart_launch(std::env::args());
            if !hidden && !debug_edge() {
                tray::show_main_window(handle);
            }
            #[cfg(debug_assertions)]
            if debug_edge() {
                show_for_scripts(handle);
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            #[cfg(mobile)]
            let _ = (window, event);
            // Closing only hides the window (the music, the Dock and the tray icon
            // stay), unless "keep in the tray" is off: then it quits. Minimizing
            // is left to the system (the window goes to the Dock / taskbar).
            #[cfg(desktop)]
            if let WindowEvent::CloseRequested { api, .. } = event {
                let app = window.app_handle();
                let to_tray = app
                    .try_state::<state::Shared>()
                    .is_none_or(|st| st.settings.get().close_to_tray);
                api.prevent_close();
                if to_tray {
                    let _ = window.hide();
                } else {
                    app.exit(0);
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            commands::get_settings,
            commands::save_settings,
            commands::get_libraries,
            commands::save_library,
            commands::set_library_enabled,
            commands::remove_library,
            commands::test_folder,
            commands::pick_folder,
            commands::music_permission,
            commands::test_connection,
            commands::get_connection_status,
            commands::retry_connection,
            commands::start_scan,
            commands::cancel_scan,
            commands::get_scan_status,
            commands::get_genres,
            commands::play_genres,
            commands::play_album,
            commands::toggle_pause,
            commands::next,
            commands::set_volume,
            commands::seek,
            commands::set_fill_speakers,
            commands::set_restore_rate,
            commands::set_close_to_tray,
            commands::set_mini,
            commands::set_mic,
            commands::mic_respond,
            commands::list_devices,
            commands::set_device,
            commands::set_crossfade,
            commands::set_normalize,
            commands::ban_current,
            commands::list_banned,
            commands::unban,
            commands::merge_genre,
            commands::list_merges,
            commands::unmerge_genre,
            commands::known_genres,
            commands::get_locale,
            commands::list_languages,
            commands::set_language,
            commands::list_artists,
            commands::search_songs,
            commands::get_call_quality,
            commands::list_albums,
            commands::now_playing,
            commands::list_unreadable,
            commands::unreadable_count,
            commands::retry_unreadable,
            commands::reset_settings,
            commands::clear_library,
            commands::previous,
            commands::get_position,
            commands::get_playlist,
            commands::playlist_facets,
            commands::playlist_jump,
            commands::playlist_add,
            commands::playlist_add_genres,
            commands::playlist_add_album,
            commands::playlist_remove,
            commands::playlist_move,
            commands::playlist_new,
            commands::playlist_asks_replace,
            commands::play_track,
            commands::playlist_randomize,
            commands::playlist_play_filtered,
            commands::playlist_export_hint,
            commands::list_album_tracks,
            commands::set_resume_autoplay,
            commands::playlist_export_save,
            commands::lookup_services,
            commands::lookup_track,
            commands::lookup_artist,
            commands::lookup_current,
            commands::current_song_text,
            commands::set_lookup_service,
            commands::app_about,
            commands::app_usage,
            commands::open_project_page,
            commands::open_local_network_settings,
            visual::visual_start,
            visual::visual_stop,
            visual::visual_fullscreen,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application");
    #[cfg(target_os = "macos")]
    if debug_edge() {
        // Cannot come to the front while it starts.
        app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
    }
    app.run(|app, event| match event {
        tauri::RunEvent::Exit => {
            if let Some(st) = app.try_state::<state::Shared>() {
                st.save_playlist_now();
                if let Err(e) = st.settings.flush() {
                    log::warn!("cannot save settings on exit: {e}");
                }
            }
        }
        // A click on the Dock icon (also with the window hidden or minimized).
        #[cfg(target_os = "macos")]
        tauri::RunEvent::Reopen { .. } => tray::show_main_window(app),
        _ => {}
    });
}

#[cfg(not(debug_assertions))]
fn debug_edge() -> bool {
    false
}

/// Debug builds only: `SMP_DEBUG_EDGE=1` parks the window past the right edge of the
/// screen but for a strip, never in front, so a script can take pictures of it
/// (`screencapture -l`) without disturbing whoever uses the computer.
#[cfg(debug_assertions)]
fn debug_edge() -> bool {
    std::env::var_os("SMP_DEBUG_EDGE").is_some()
}

/// Shows the parked window and, once the page is up, runs the JavaScript in
/// `SMP_DEBUG_JS` in it.
#[cfg(debug_assertions)]
fn show_for_scripts(app: &tauri::AppHandle) {
    let Some(window) = app.get_webview_window("main") else {
        return;
    };
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_secs(1));
        #[cfg(target_os = "macos")]
        let _ = window
            .app_handle()
            .set_activation_policy(tauri::ActivationPolicy::Accessory);
        #[cfg(desktop)]
        {
            let _ = window.show();
            let _ = window.set_visible_on_all_workspaces(true);
            let _ = window.set_always_on_top(true);
            if let Ok(Some(monitor)) = window.primary_monitor() {
                let right = monitor.position().x + monitor.size().width as i32;
                let _ = window.set_position(tauri::PhysicalPosition::new(right - 4, 200));
            }
        }
        std::thread::sleep(std::time::Duration::from_secs(2));
        if let Ok(js) = std::env::var("SMP_DEBUG_JS") {
            let _ = window.eval(js);
        }
    });
}

#[cfg(test)]
mod tests {
    use log::{Level, Log, Metadata};

    fn enabled(target: &str, level: Level) -> bool {
        let logger = env_logger::Builder::new()
            .parse_filters(super::LOG_FILTER)
            .build();
        logger.enabled(&Metadata::builder().target(target).level(level).build())
    }

    #[test]
    fn log_filter_shows_app_info_but_keeps_smb_at_warn() {
        assert!(enabled("fxmp::state", Level::Info));
        assert!(enabled("fxmp", Level::Info));
        assert!(enabled("fxmp_core::scan", Level::Info));
        assert!(!enabled("smb::session::setup", Level::Info));
        assert!(enabled("smb::session::setup", Level::Warn));
    }
}
