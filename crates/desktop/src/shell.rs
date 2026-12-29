//! What the app is outside its window: the tray icon, the media keys, the "new
//! track" notification. Lives on the main thread.

use std::cell::{Cell, RefCell};
use std::ffi::c_void;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use fxmp_app::i18n::{self, t, tf};
use fxmp_app::notification::notification_text;
use fxmp_app::state::NowPlaying;
use fxmp_app::tray_click::{self, ClickAction, ClickClassifier};
use fxmp_app::tray_menu::*;
use fxmp_app::{lock, App};
use fxmp_core::TrackId;
use slint::ComponentHandle;
use souvlaki::{MediaControlEvent, MediaControls, MediaMetadata, MediaPlayback, PlatformConfig};
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};

use crate::view::{later, View};

const IDLE: &str = "fxmp";

/// The items that are only relabelled, by id, with the keys of their texts.
const PLAIN: [(&str, &str); 7] = [
    ("previous", "player.previous"),
    ("next", "player.next"),
    ("ban", "player.ban"),
    ("lookup", "tray.lookup_current"),
    ("copy", "tray.copy_current"),
    ("show", "tray.show"),
    ("quit", "tray.quit"),
];
/// The items that need a current track.
const NEEDS_TRACK: [&str; 4] = ["previous", "ban", "lookup", "copy"];

thread_local! {
    static SHELL: RefCell<Option<Shell>> = const { RefCell::new(None) };
}

struct Shell {
    app: Arc<App>,
    icon: TrayIcon,
    now: MenuItem,
    toggle: MenuItem,
    plain: Vec<MenuItem>,
    genres: Submenu,
    volume: Submenu,
    output: Submenu,
    shown_genres: RefCell<Vec<GenreEntry>>,
    media: RefCell<Option<MediaControls>>,
    playing: RefCell<Option<NowPlaying>>,
    last_track: Cell<Option<TrackId>>,
}

/// Creates the tray icon and takes the media keys. `hwnd` is the window Windows ties
/// the media keys to.
pub fn init(
    view: &View,
    app: &Arc<App>,
    hwnd: Option<*mut c_void>,
) -> Result<(), Box<dyn std::error::Error>> {
    let item = |id: &str, text: &str, on| MenuItem::with_id(id, menu_text(text), on, None);
    let plain = PLAIN.map(|(id, key)| item(id, &t(key), !NEEDS_TRACK.contains(&id)));
    let lang = i18n::current();
    let now = item("now", &track_label(&lang, None), false);
    let toggle = item("toggle", &pause_label(&lang, None), false);
    let [genres, volume, output] = ["tray.genre", "tray.volume", "tray.output"]
        .map(|key| Submenu::new(menu_text(&t(key)), true));
    let version = [("version", env!("CARGO_PKG_VERSION"))];
    let version = item("version", &tf("about.version", &version), false);
    let line = PredefinedMenuItem::separator;
    let [previous, next, ban, lookup, copy, show, quit] = &plain;
    let menu = Menu::with_items(&[
        &now,
        &line(),
        &toggle,
        previous,
        next,
        ban,
        &line(),
        lookup,
        copy,
        &line(),
        &genres,
        &volume,
        &output,
        &line(),
        show,
        quit,
        &line(),
        &version,
    ])?;
    let picture = view
        .ui
        .get_tray_icon()
        .to_rgba8()
        .ok_or("tray icon: no pixels")?;
    let icon = Icon::from_rgba(
        picture.as_bytes().to_vec(),
        picture.width(),
        picture.height(),
    )?;
    let icon = TrayIconBuilder::new()
        .with_icon(icon)
        .with_tooltip(IDLE)
        .with_menu(Box::new(menu))
        .with_menu_on_left_click(false)
        .build()?;
    MenuEvent::set_event_handler(Some(|e: MenuEvent| {
        later(move |v| menu_command(v, &e.id().0))
    }));
    watch_clicks();
    let media = media_keys(hwnd).map_err(|e| log::warn!("media keys unavailable: {e}"));
    let shell = Shell {
        app: app.clone(),
        icon,
        now,
        toggle,
        plain: plain.into(),
        genres,
        volume,
        output,
        shown_genres: Default::default(),
        media: RefCell::new(media.ok()),
        playing: Default::default(),
        last_track: Default::default(),
    };
    SHELL.with(|s| *s.borrow_mut() = Some(shell));
    refresh_genres();
    refresh_audio();
    let playing = app.now_playing()?;
    with(|s| s.show_now_playing(playing));
    Ok(())
}

/// Removes the icon: Windows keeps that of an app that just ends until the mouse
/// passes over it.
pub fn remove() {
    SHELL.with(|s| s.borrow_mut().take());
}

fn with(f: impl FnOnce(&Shell)) {
    SHELL.with(|s| {
        if let Some(shell) = &*s.borrow() {
            f(shell);
        }
    });
}

pub fn now_playing(np: Option<NowPlaying>) {
    with(|s| s.show_now_playing(np));
}

/// Shows the texts in the app's language.
pub fn relabel() {
    with(|s| {
        for (item, (_, key)) in s.plain.iter().zip(PLAIN) {
            item.set_text(menu_text(&t(key)));
        }
        s.genres.set_text(menu_text(&t("tray.genre")));
        s.volume.set_text(menu_text(&t("tray.volume")));
        s.output.set_text(menu_text(&t("tray.output")));
        s.show_track_label(s.playing.borrow().as_ref());
    });
    refresh_genres();
    refresh_audio();
}

/// Reads the genres on a thread and lists them.
pub fn refresh_genres() {
    with(|s| {
        let app = s.app.clone();
        std::thread::spawn(move || {
            let st = app.state();
            let genres = match lock(&st.query).genres() {
                Ok(genres) => genres,
                Err(e) => return log::warn!("tray genre menu: {e}"),
            };
            let last = st.settings.get().last_selection;
            let entries = genre_entries(&i18n::current(), &genres, &last);
            later(move |_| with(|s| s.show_genres(entries)));
        });
    });
}

/// Lists the volume steps and the output devices (read on a thread).
pub fn refresh_audio() {
    with(|s| {
        let app = s.app.clone();
        std::thread::spawn(move || {
            let (settings, lang) = (app.settings(), i18n::current());
            let devices = app.devices().unwrap_or_default();
            let volume = volume_entries(&lang, settings.volume);
            let output = output_entries(&lang, &devices, settings.device.as_deref());
            later(move |_| {
                with(|s| {
                    show_checks(&s.volume, &volume);
                    show_checks(&s.output, &output);
                });
            });
        });
    });
}

fn clear(menu: &Submenu) {
    while menu.remove_at(0).is_some() {}
}

fn show_checks(menu: &Submenu, entries: &[CheckEntry]) {
    clear(menu);
    for e in entries {
        let item = CheckMenuItem::with_id(&e.id, menu_text(&e.label), true, e.checked, None);
        if let Err(e) = menu.append(&item) {
            log::warn!("tray audio menu: {e}");
        }
    }
}

impl Shell {
    fn show_genres(&self, entries: Vec<GenreEntry>) {
        if *self.shown_genres.borrow() == entries {
            return;
        }
        clear(&self.genres);
        for e in &entries {
            let item = MenuItem::with_id(&e.id, menu_text(&e.label), true, None);
            if let Err(e) = self.genres.append(&item) {
                log::warn!("tray genre menu: {e}");
            }
        }
        *self.shown_genres.borrow_mut() = entries;
    }

    fn show_track_label(&self, np: Option<&NowPlaying>) {
        let lang = i18n::current();
        let label = track_label(&lang, np);
        self.now.set_text(menu_text(&label));
        self.toggle.set_text(pause_label(&lang, np));
        self.toggle.set_enabled(np.is_some());
        for (item, (id, _)) in self.plain.iter().zip(PLAIN) {
            item.set_enabled(np.is_some() || !NEEDS_TRACK.contains(&id));
        }
        let tip = if np.is_some() { label.as_str() } else { IDLE };
        if let Err(e) = self.icon.set_tooltip(Some(tip)) {
            log::warn!("tray: {e}");
        }
    }

    fn show_now_playing(&self, np: Option<NowPlaying>) {
        self.show_track_label(np.as_ref());
        self.show_media(np.as_ref());
        // Also told on a pause: only a new track is announced.
        let id = np.as_ref().map(|n| n.id);
        let new_track = self.last_track.replace(id) != id;
        if let Some(np) = np
            .as_ref()
            .filter(|_| new_track && self.app.settings().notify)
        {
            let (title, body) = notification_text(np);
            crate::platform::notify(&title, &body);
        }
        *self.playing.borrow_mut() = np;
    }

    fn show_media(&self, np: Option<&NowPlaying>) {
        let mut media = self.media.borrow_mut();
        let Some(controls) = media.as_mut() else {
            return;
        };
        let metadata = np.map_or_else(MediaMetadata::default, |n| MediaMetadata {
            title: Some(&n.title),
            artist: Some(n.artist.as_str()).filter(|a| !a.is_empty()),
            album: Some(n.album.as_str()).filter(|a| !a.is_empty()),
            ..Default::default()
        });
        let playback = match np {
            Some(n) if n.paused => MediaPlayback::Paused { progress: None },
            Some(_) => MediaPlayback::Playing { progress: None },
            None => MediaPlayback::Stopped,
        };
        let shown = controls.set_metadata(metadata);
        if let Err(e) = shown.and_then(|()| controls.set_playback(playback)) {
            log::warn!("now playing: {e:?}");
        }
    }
}

fn media_keys(hwnd: Option<*mut c_void>) -> Result<MediaControls, String> {
    let config = PlatformConfig {
        display_name: "fxmp",
        dbus_name: "hr.pvt.fxmp",
        hwnd,
    };
    let mut controls = MediaControls::new(config).map_err(|e| format!("{e:?}"))?;
    let playing = |v: &View| matches!(v.app().now_playing(), Ok(Some(np)) if !np.paused);
    controls
        .attach(move |event| {
            later(move |v| match event {
                MediaControlEvent::Toggle => v.command("toggle", ""),
                MediaControlEvent::Play if !playing(v) => v.command("toggle", ""),
                MediaControlEvent::Pause | MediaControlEvent::Stop if playing(v) => {
                    v.command("toggle", "");
                }
                MediaControlEvent::Next => v.command("next", ""),
                MediaControlEvent::Previous => v.command("previous", ""),
                MediaControlEvent::Raise => show_window(v),
                _ => {}
            });
        })
        .map_err(|e| format!("{e:?}"))?;
    Ok(controls)
}

/// One left click is "Play/Pause" (once the double-click time is over), two are
/// "Next". The devices are read again when the menu opens, for the next time.
fn watch_clicks() {
    let window = tray_click::window_for(tray_click::system_interval(), cfg!(windows));
    let clicks = Arc::new(Mutex::new(ClickClassifier::new(window)));
    TrayIconEvent::set_event_handler(Some(move |event| {
        let now = Instant::now();
        let action = match event {
            TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } => lock(&clicks).click(now),
            TrayIconEvent::DoubleClick {
                button: MouseButton::Left,
                ..
            } => lock(&clicks).double_click(now),
            TrayIconEvent::Click {
                button: MouseButton::Right,
                button_state: MouseButtonState::Down,
                ..
            } => return later(|_| refresh_audio()),
            _ => return,
        };
        match action {
            ClickAction::Double => later(|v| v.command("next", "")),
            ClickAction::Wait(seq) => {
                let clicks = clicks.clone();
                std::thread::spawn(move || {
                    std::thread::sleep(window);
                    if lock(&clicks).due(seq, Instant::now()) {
                        later(|v| v.command("toggle", ""));
                    }
                });
            }
            ClickAction::Ignore => {}
        }
    }));
}

fn menu_command(view: &std::rc::Rc<View>, id: &str) {
    match id {
        "toggle" | "previous" | "next" | "lookup" => view.command(id, ""),
        "copy" => view.command("copy-current", ""),
        // The window may be closed: a notification says which track it was.
        "ban" => view.act(|a| {
            let song = a.current_song_text()?;
            a.ban_current()?;
            if let Some(song) = song {
                crate::platform::notify(&tf("player.banned", &[("track", &song)]), "");
            }
            Ok(())
        }),
        "show" => show_window(view),
        "quit" => drop(slint::quit_event_loop()),
        _ => {
            if let Some(volume) = volume_pick(id) {
                view.number("volume", volume);
            } else if let Some(device) = output_pick(id) {
                view.act(move |a| a.set_device(device));
            } else if let Some(pick) = genre_pick(id) {
                // The question about the current playlist is asked in the window.
                if view.app().playlist_asks_replace() {
                    show_window(view);
                }
                match pick {
                    GenrePick::All => view.command("play-all", ""),
                    GenrePick::One(key) => view.command("genre-play", &key),
                }
            }
        }
    }
}

/// Shows, restores and focuses the window.
pub fn show_window(view: &View) {
    use slint::winit_030::WinitWindowAccessor;
    if let Err(e) = view.ui.show() {
        return log::error!("window: {e}");
    }
    view.ui.window().with_winit_window(|w| {
        w.set_minimized(false);
        w.focus_window();
    });
}
