//! Menu bar (tray) icon and its menu.

use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use fxmp_core::audio::output::list_output_devices;
use fxmp_core::audio::player::Command;
use tauri::image::Image;
use tauri::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Listener, Manager, Wry};

use crate::commands::spawn_action;
use crate::i18n::{self, tr};
use crate::lookup;
use crate::state::{self, lock, AppState, NowPlaying};
use crate::tray_click::{self, ClickAction, ClickClassifier};
use fxmp_app::api::{
    ban_current_now, next_now, play_genres_now, play_pause_now, playlist_asks_replace,
    previous_now, set_device_now, set_volume_now,
};
use fxmp_app::tray_menu::*;

/// The tray icon. On macOS a template glyph the system recolours for light and
/// dark menu bars; Windows draws it as it is, so there it is the coloured app icon,
/// seen on light and dark taskbars alike.
#[cfg(target_os = "macos")]
const TRAY_ICON: &[u8] = include_bytes!("../icons/tray-next@2x.png");
#[cfg(not(target_os = "macos"))]
const TRAY_ICON: &[u8] = include_bytes!("../icons/32x32.png");

/// Genres change in bursts (every few seconds during a scan): the submenu is rebuilt
/// once they settle for this long.
const GENRE_MENU_DEBOUNCE: Duration = Duration::from_secs(1);
const TOOLTIP_IDLE: &str = "fxmp";
const ID_TOGGLE: &str = "toggle";
const ID_PREVIOUS: &str = "previous";
const ID_NEXT: &str = "next";
const ID_BAN: &str = "ban";
const ID_LOOKUP: &str = "lookup";
const ID_COPY: &str = "copy";
const ID_SHOW: &str = "show";
const ID_QUIT: &str = "quit";

/// The tray icon and the menu items that change.
struct Tray {
    icon: TrayIcon,
    now: MenuItem<Wry>,
    pause: MenuItem<Wry>,
    previous: MenuItem<Wry>,
    next: MenuItem<Wry>,
    ban: MenuItem<Wry>,
    lookup: MenuItem<Wry>,
    copy: MenuItem<Wry>,
    volume: Submenu<Wry>,
    output: Submenu<Wry>,
    genres: Submenu<Wry>,
    show: MenuItem<Wry>,
    quit: MenuItem<Wry>,
    rebuild_genres: Sender<()>,
    rebuild_audio: Sender<()>,
    clicks: Mutex<ClickClassifier>,
}

/// Creates the tray icon. Runs on the main thread, after `AppState::init`.
pub fn init(app: &AppHandle) -> tauri::Result<()> {
    let lang = i18n::current();
    let item = |id: &str, key: &str, enabled: bool| {
        MenuItem::with_id(app, id, menu_text(&tr(&lang, key)), enabled, None::<&str>)
    };
    let now = MenuItem::with_id(
        app,
        "now",
        menu_text(&track_label(&lang, None)),
        false,
        None::<&str>,
    )?;
    let pause = MenuItem::with_id(
        app,
        ID_TOGGLE,
        pause_label(&lang, None),
        false,
        None::<&str>,
    )?;
    let previous = item(ID_PREVIOUS, "player.previous", false)?;
    let next = item(ID_NEXT, "player.next", true)?;
    let ban = item(ID_BAN, "player.ban", false)?;
    let lookup = item(ID_LOOKUP, "tray.lookup_current", false)?;
    let copy = item(ID_COPY, "tray.copy_current", false)?;
    // Filled in the background: neither the catalog nor the audio devices are
    // queried on the main thread.
    let volume = Submenu::with_items(app, menu_text(&tr(&lang, "tray.volume")), true, &[])?;
    let output = Submenu::with_items(app, menu_text(&tr(&lang, "tray.output")), true, &[])?;
    let genres = Submenu::with_items(app, menu_text(&tr(&lang, "tray.genre")), true, &[])?;
    let show = item(ID_SHOW, "tray.show", true)?;
    let quit = item(ID_QUIT, "tray.quit", true)?;
    let version = MenuItem::with_id(
        app,
        "version",
        menu_text(&crate::about::about(app).text),
        false,
        None::<&str>,
    )?;
    let menu = Menu::with_items(
        app,
        &[
            &now,
            &PredefinedMenuItem::separator(app)?,
            &pause,
            &previous,
            &next,
            &ban,
            &PredefinedMenuItem::separator(app)?,
            &lookup,
            &copy,
            &PredefinedMenuItem::separator(app)?,
            &genres,
            &volume,
            &output,
            &PredefinedMenuItem::separator(app)?,
            &show,
            &quit,
            &PredefinedMenuItem::separator(app)?,
            &version,
        ],
    )?;
    let window = tray_click::window_for(tray_click::system_interval(), cfg!(windows));
    log::info!("tray: double-click window {} ms", window.as_millis());
    let icon = TrayIconBuilder::with_id("main")
        .icon(Image::from_bytes(TRAY_ICON)?)
        .icon_as_template(cfg!(target_os = "macos"))
        .tooltip(TOOLTIP_IDLE)
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(on_menu_event)
        .on_tray_icon_event(|tray, event| on_icon_event(tray.app_handle(), event))
        .build(app)?;

    let (tx, rx) = mpsc::channel();
    let (audio_tx, audio_rx) = mpsc::channel();
    app.manage(Tray {
        icon,
        now,
        pause,
        previous,
        next,
        ban,
        lookup,
        copy,
        volume,
        output,
        genres,
        show,
        quit,
        rebuild_genres: tx,
        rebuild_audio: audio_tx,
        clicks: Mutex::new(ClickClassifier::new(window)),
    });
    spawn_audio_menu_thread(app, audio_rx)?;
    refresh_audio(app);

    let handle = app.clone();
    std::thread::Builder::new()
        .name("tray-genres".into())
        .spawn(move || {
            let mut shown = Vec::new();
            while rx.recv().is_ok() {
                std::thread::sleep(GENRE_MENU_DEBOUNCE);
                while rx.try_recv().is_ok() {}
                if let Err(e) = rebuild_genre_menu(&handle, &mut shown) {
                    log::warn!("tray genre menu: {e}");
                }
            }
        })?;
    refresh_genres(app);
    let handle = app.clone();
    app.listen_any("genres-changed", move |_| refresh_genres(&handle));
    let handle = app.clone();
    state::on_now_playing(app, move |np| show_now_playing(&handle, np));
    Ok(())
}

/// Left clicks: one is "Play/Pause" (after the double-click window), two are
/// "Next". A right click opens the menu; the device list is read again for
/// the next time.
fn on_icon_event(app: &AppHandle, event: TrayIconEvent) {
    let now = Instant::now();
    let action = match event {
        TrayIconEvent::Click {
            button: MouseButton::Left,
            button_state: MouseButtonState::Up,
            ..
        } => clicks(app, |c| c.click(now)),
        TrayIconEvent::DoubleClick {
            button: MouseButton::Left,
            ..
        } => clicks(app, |c| c.double_click(now)),
        TrayIconEvent::Click {
            button: MouseButton::Right,
            button_state: MouseButtonState::Down,
            ..
        } => {
            refresh_audio(app);
            None
        }
        _ => None,
    };
    match action {
        Some(ClickAction::Double) => {
            log::debug!("tray: double click, next track");
            spawn_action(app, "next", |_, st| {
                next_now(st);
                Ok(())
            });
        }
        Some(ClickAction::Wait(seq)) => {
            let handle = app.clone();
            let window = clicks(app, |c| c.window()).unwrap_or(tray_click::MAX_WINDOW);
            let spawned = std::thread::Builder::new()
                .name("tray-click".into())
                .spawn(move || {
                    std::thread::sleep(window);
                    if clicks(&handle, |c| c.due(seq, Instant::now())) == Some(true) {
                        log::debug!("tray: single click, play/pause");
                        spawn_action(&handle, "play/pause", |_, st| {
                            play_pause_now(st, Command::TogglePause);
                            Ok(())
                        });
                    }
                });
            if let Err(e) = spawned {
                log::warn!("tray click: {e}");
            }
        }
        Some(ClickAction::Ignore) | None => {}
    }
}

fn clicks<T>(app: &AppHandle, f: impl FnOnce(&mut ClickClassifier) -> T) -> Option<T> {
    app.try_state::<Tray>().map(|t| f(&mut lock(&t.clicks)))
}

/// Schedules a refresh of the "Volume" and "Output" submenus: after a volume or
/// device change (from anywhere), a settings change, a language change, and when
/// the menu is opened. No-op before the tray exists.
pub fn refresh_audio(app: &AppHandle) {
    if let Some(tray) = app.try_state::<Tray>() {
        let _ = tray.rebuild_audio.send(());
    }
}

/// The devices are listed on this thread, never on the main or the audio thread.
fn spawn_audio_menu_thread(app: &AppHandle, rx: Receiver<()>) -> tauri::Result<()> {
    let handle = app.clone();
    std::thread::Builder::new()
        .name("tray-audio".into())
        .spawn(move || {
            let mut shown_volume = Vec::new();
            let mut shown_output = Vec::new();
            while rx.recv().is_ok() {
                while rx.try_recv().is_ok() {}
                let lang = i18n::current();
                let settings = handle.state::<state::Shared>().settings.get();
                let devices = list_output_devices();
                let volume = volume_entries(&lang, settings.volume);
                let output = output_entries(&lang, &devices, settings.device.as_deref());
                let tray = handle.state::<Tray>();
                for (menu, entries, shown) in [
                    (&tray.volume, volume, &mut shown_volume),
                    (&tray.output, output, &mut shown_output),
                ] {
                    if let Err(e) = show_check_entries(&handle, menu, entries, shown) {
                        log::warn!("tray audio menu: {e}");
                    }
                }
            }
        })?;
    Ok(())
}

/// Shows `entries` in `menu`: only the checks change when the items are the same
/// as `shown`, otherwise the items are replaced.
fn show_check_entries(
    app: &AppHandle,
    menu: &Submenu<Wry>,
    entries: Vec<CheckEntry>,
    shown: &mut Vec<CheckEntry>,
) -> Result<(), String> {
    let err = |e: tauri::Error| e.to_string();
    let same_items = shown.len() == entries.len()
        && shown
            .iter()
            .zip(&entries)
            .all(|(a, b)| a.id == b.id && a.label == b.label);
    if same_items {
        // A click on a check item toggles its mark by itself: every mark is set.
        for (item, e) in menu.items().map_err(err)?.iter().zip(&entries) {
            if let Some(check) = item.as_check_menuitem() {
                check.set_checked(e.checked).map_err(err)?;
            }
        }
    } else {
        // Until the rebuild completes the submenu matches nothing, so a failure is
        // retried on the next refresh.
        shown.clear();
        for item in menu.items().map_err(err)? {
            menu.remove(&item).map_err(err)?;
        }
        for e in &entries {
            let item = CheckMenuItem::with_id(
                app,
                &e.id,
                menu_text(&e.label),
                true,
                e.checked,
                None::<&str>,
            )
            .map_err(err)?;
            menu.append(&item).map_err(err)?;
        }
    }
    *shown = entries;
    Ok(())
}

/// Schedules a rebuild of the "Genre" submenu (no-op before the tray exists).
pub fn refresh_genres(app: &AppHandle) {
    if let Some(tray) = app.try_state::<Tray>() {
        let _ = tray.rebuild_genres.send(());
    }
}

/// Replaces the "Genre" items unless they would stay the same as `shown`.
fn rebuild_genre_menu(app: &AppHandle, shown: &mut Vec<GenreEntry>) -> Result<(), String> {
    let st = app.state::<state::Shared>();
    let genres = lock(&st.query).genres().map_err(|e| e.to_string())?;
    let entries = genre_entries(&i18n::current(), &genres, &st.settings.get().last_selection);
    if entries == *shown {
        return Ok(());
    }
    let menu = &app.state::<Tray>().genres;
    let err = |e: tauri::Error| e.to_string();
    // Until the rebuild completes the submenu matches nothing, so a failure is
    // retried on the next event.
    shown.clear();
    for item in menu.items().map_err(err)? {
        menu.remove(&item).map_err(err)?;
    }
    for e in &entries {
        let item =
            MenuItem::with_id(app, &e.id, menu_text(&e.label), true, None::<&str>).map_err(err)?;
        menu.append(&item).map_err(err)?;
    }
    log::info!("tray genre menu: {} items", entries.len());
    *shown = entries;
    Ok(())
}

/// Updates the menu and tooltip in one main-thread call, so the player-event thread
/// does not wait for the main thread.
fn show_now_playing(app: &AppHandle, np: Option<NowPlaying>) {
    let handle = app.clone();
    let result = app.run_on_main_thread(move || {
        let Some(tray) = handle.try_state::<Tray>() else {
            return;
        };
        let np = np.as_ref();
        let lang = i18n::current();
        let label = track_label(&lang, np);
        let _ = tray.now.set_text(menu_text(&label));
        let _ = tray.pause.set_text(pause_label(&lang, np));
        for item in [
            &tray.pause,
            &tray.previous,
            &tray.ban,
            &tray.lookup,
            &tray.copy,
        ] {
            let _ = item.set_enabled(np.is_some());
        }
        let tooltip = if np.is_some() {
            label.as_str()
        } else {
            TOOLTIP_IDLE
        };
        let _ = tray.icon.set_tooltip(Some(tooltip));
    });
    if let Err(e) = result {
        log::warn!("tray: {e}");
    }
}

/// Relabels the menu after a language change.
pub fn relabel(app: &AppHandle) {
    let handle = app.clone();
    let result = app.run_on_main_thread(move || {
        let Some(tray) = handle.try_state::<Tray>() else {
            return;
        };
        let lang = i18n::current();
        let text = |key: &str| menu_text(&tr(&lang, key));
        let _ = tray.previous.set_text(text("player.previous"));
        let _ = tray.next.set_text(text("player.next"));
        let _ = tray.ban.set_text(text("player.ban"));
        let _ = tray.lookup.set_text(text("tray.lookup_current"));
        let _ = tray.copy.set_text(text("tray.copy_current"));
        let _ = tray.volume.set_text(text("tray.volume"));
        let _ = tray.output.set_text(text("tray.output"));
        let _ = tray.genres.set_text(text("tray.genre"));
        let _ = tray.show.set_text(text("tray.show"));
        let _ = tray.quit.set_text(text("tray.quit"));
    });
    if let Err(e) = result {
        log::warn!("tray: {e}");
    }
    let np = lock(&app.state::<state::Shared>().now_playing).clone();
    show_now_playing(app, np);
    // The genre entries now differ ("All", "Unknown"), so the submenu is rebuilt;
    // so do the volume steps and "System default".
    refresh_genres(app);
    refresh_audio(app);
}

/// Runs on the main thread: anything that touches the catalog goes to a thread.
fn on_menu_event(app: &AppHandle, event: MenuEvent) {
    let id = event.id().as_ref();
    match id {
        ID_TOGGLE => spawn_action(app, "play/pause", |_, st| {
            play_pause_now(st, Command::TogglePause);
            Ok(())
        }),
        ID_PREVIOUS => spawn_action(app, "previous", |_, st| previous_now(st)),
        ID_NEXT => spawn_action(app, "next", |_, st| {
            next_now(st);
            Ok(())
        }),
        ID_BAN => spawn_action(app, "ban", |_, st| ban_and_tell(st)),
        ID_LOOKUP => spawn_action(app, "look up", |app, st| lookup::open_current(app, st)),
        ID_COPY => spawn_action(app, "copy", |app, st| copy_current(app, st)),
        ID_SHOW => show_main_window(app),
        ID_QUIT => app.exit(0),
        _ => {
            if let Some(v) = volume_pick(id) {
                spawn_action(app, "volume", move |_, st| {
                    set_volume_now(st, v);
                    Ok(())
                });
            } else if let Some(device) = output_pick(id) {
                spawn_action(app, "output", move |_, st| {
                    set_device_now(st, device);
                    Ok(())
                });
            } else if let Some(pick) = genre_pick(id) {
                let keys = match pick {
                    GenrePick::All => Vec::new(),
                    GenrePick::One(key) => vec![key],
                };
                spawn_action(app, "play genre", move |app, st| {
                    if playlist_asks_replace(st) && !confirm_replace(app) {
                        return Ok(());
                    }
                    play_genres_now(st, keys)
                });
            }
        }
    }
}

/// Bans the playing track at once; a notification tells which one (the window may
/// be closed).
fn ban_and_tell(st: &AppState) -> Result<(), String> {
    let track = fxmp_app::api::current_song_text(st)?;
    ban_current_now(st)?;
    if let Some(track) = track {
        st.host
            .notify(&i18n::tf("player.banned", &[("track", &track)]), "");
    }
    Ok(())
}

/// Asks before a playlist with tracks added by hand is replaced (not on the main
/// thread: it waits for the answer).
fn confirm_replace(app: &AppHandle) -> bool {
    use tauri_plugin_dialog::{DialogExt, MessageDialogButtons};
    app.dialog()
        .message(i18n::t("playlist.replace_text"))
        .title(i18n::t("playlist.replace_title"))
        .buttons(MessageDialogButtons::OkCancelCustom(
            i18n::t("playlist.replace_button"),
            i18n::t("common.cancel"),
        ))
        .blocking_show()
}

/// "Copy current song": "Artist – Title (Year)" on the clipboard.
fn copy_current(app: &AppHandle, st: &AppState) -> Result<(), String> {
    use tauri_plugin_clipboard_manager::ClipboardExt;
    let text =
        fxmp_app::api::current_song_text(st)?.ok_or_else(|| i18n::t("err.nothing_playing"))?;
    let handle = app.clone();
    app.run_on_main_thread(move || {
        if let Err(e) = handle.clipboard().write_text(text) {
            log::warn!("clipboard: {e}");
        }
    })
    .map_err(|e| e.to_string())
}

/// Shows, restores and focuses the main window.
pub fn show_main_window(app: &AppHandle) {
    let Some(w) = app.get_webview_window("main") else {
        return;
    };
    let _ = w.show();
    let _ = w.unminimize();
    let _ = w.set_focus();
}
