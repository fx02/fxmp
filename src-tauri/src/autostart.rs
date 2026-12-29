//! Start at login (a LaunchAgent on macOS), kept in line with the `autostart` setting.

use tauri::AppHandle;
use tauri_plugin_autostart::{MacosLauncher, ManagerExt};

pub use fxmp_app::login_item::*;

pub fn plugin() -> tauri::plugin::TauriPlugin<tauri::Wry> {
    tauri_plugin_autostart::init(MacosLauncher::LaunchAgent, Some(vec![LAUNCH_ARG]))
}

/// Makes start at login match `enabled`; at startup an enabled item is rewritten so
/// it points at the running app. Debug builds only log.
pub fn apply(app: &AppHandle, enabled: bool, at_startup: bool) -> Result<(), String> {
    let launcher = app.autolaunch();
    let debug = cfg!(debug_assertions);
    // A debug build never reads or writes the login item.
    let current = !debug && launcher.is_enabled().map_err(|e| e.to_string())?;
    let result = match login_item_action(debug, enabled, current, at_startup) {
        LoginItemAction::Keep => return Ok(()),
        LoginItemAction::SkipDebug => {
            log::info!("debug build: start at login left unchanged (setting: {enabled})");
            return Ok(());
        }
        LoginItemAction::Enable => launcher.enable(),
        LoginItemAction::Disable => launcher.disable(),
    };
    result.map_err(|e| e.to_string())?;
    log::info!(
        "start at login {}",
        if enabled { "enabled" } else { "disabled" }
    );
    Ok(())
}
