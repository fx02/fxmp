//! The window's state and what its controls do. Everything here runs on the UI
//! thread; the core is called on others ([`View::act`], [`View::fetch`]).

mod prefs;

use std::cell::{Cell, RefCell};
use std::collections::{BTreeSet, HashMap};
use std::rc::Rc;
use std::sync::mpsc::{self, Sender};
use std::sync::Arc;
use std::time::Duration;

use fxmp_app::api::{AddAt, Album, AlbumTrack, Genre, SongMatches};
use fxmp_app::connection::{ConnStatus, StatusPayload};
use fxmp_app::i18n::{self, t, tf};
use fxmp_app::lookup::Service;
use fxmp_app::mic::Answer;
use fxmp_app::playlist::{PlaylistFacets, PlaylistPage, QueueFilter};
use fxmp_app::state::{CallQuality, NowPlaying, PositionPayload};
use fxmp_app::App;
use fxmp_core::search::fold;
use fxmp_core::TrackId;
use slint::{ComponentHandle, Model, ModelRc, SharedString, Timer, TimerMode, VecModel};

use crate::playlist_model::{PlaylistModel, PAGE};
use crate::texts::{self, tn, GenreRow};
use crate::visual::{Running, EFFECTS};
use crate::{Api, ArtistItem, Browse, GenreItem, MainWindow, Tr};

const TOAST: Duration = Duration::from_secs(4);
/// How long the ban button asks "Sure?".
const BAN_SURE: Duration = Duration::from_secs(3);
const SEARCH_DELAY: Duration = Duration::from_millis(250);

thread_local! {
    static VIEW: RefCell<Option<Rc<View>>> = const { RefCell::new(None) };
}

/// Runs `f` with the view on the UI thread, from any thread.
pub fn later(f: impl FnOnce(&Rc<View>) + Send + 'static) {
    // Fails only once the event loop has ended.
    let _ = slint::invoke_from_event_loop(move || {
        if let Some(view) = VIEW.with(|v| v.borrow().clone()) {
            f(&view);
        }
    });
}

type Job = Box<dyn FnOnce(&App) + Send>;
type Answered = Box<dyn FnOnce(&Rc<View>)>;

pub struct View {
    pub ui: MainWindow,
    pub app: Arc<App>,
    /// Short commands, done in the order given.
    jobs: Sender<Job>,
    genres: RefCell<Vec<Genre>>,
    genre_filter: RefCell<String>,
    checked: RefCell<BTreeSet<String>>,
    playlist: Rc<PlaylistModel>,
    playlist_text: RefCell<String>,
    facets: RefCell<Option<PlaylistFacets>>,
    /// The playlist read last; answers to older questions are dropped.
    playlist_seq: Cell<u64>,
    /// The current track's row (with the filter).
    current_row: Cell<Option<usize>>,
    artists: RefCell<Artists>,
    search_seq: Cell<u64>,
    duration: Cell<Option<u64>>,
    /// What "OK" in the open question does.
    question: RefCell<Option<Answered>>,
    /// The genre "Merge into…" was chosen for.
    merging: RefCell<Option<(String, String)>>,
    known_genres: Vec<String>,
    prefs_state: RefCell<prefs::PrefsState>,
    /// The connection problem shown last, so each is shown once.
    problem: RefCell<String>,
    visual: RefCell<Option<Running>>,
    visual_effect: Cell<usize>,
    /// The tab the visualization was opened from.
    visual_from: RefCell<String>,
    toast: Timer,
    ban: Timer,
    search: Timer,
}

#[derive(Default)]
struct Artists {
    names: Vec<String>,
    filter: String,
    open: HashMap<String, Vec<Album>>,
    open_albums: HashMap<(String, String), Vec<AlbumTrack>>,
    songs: Option<SongMatches>,
}

/// Saves what is only in memory; the app ends after this.
#[cfg(windows)]
pub fn shut_down() {
    VIEW.with(|v| {
        if let Some(view) = &*v.borrow() {
            view.app.shutdown();
        }
    });
}

impl View {
    /// Wires the window to the core and fills it.
    pub fn attach(ui: MainWindow, app: Arc<App>) -> Rc<View> {
        let (jobs, rx) = mpsc::channel::<Job>();
        let worker = app.clone();
        std::thread::Builder::new()
            .name("ui-commands".into())
            .spawn(move || rx.into_iter().for_each(|job| job(&worker)))
            .expect("a thread starts");
        let known_genres = app.known_genres();
        let view = Rc::new(View {
            ui,
            app,
            jobs,
            genres: Default::default(),
            genre_filter: Default::default(),
            checked: Default::default(),
            playlist: Rc::new(PlaylistModel::default()),
            playlist_text: Default::default(),
            facets: Default::default(),
            playlist_seq: Cell::new(0),
            current_row: Cell::new(None),
            artists: Default::default(),
            search_seq: Cell::new(0),
            duration: Cell::new(None),
            question: Default::default(),
            merging: Default::default(),
            known_genres,
            prefs_state: Default::default(),
            problem: Default::default(),
            visual: Default::default(),
            visual_effect: Default::default(),
            visual_from: Default::default(),
            toast: Timer::default(),
            ban: Timer::default(),
            search: Timer::default(),
        });
        VIEW.with(|v| *v.borrow_mut() = Some(view.clone()));
        let api = view.ui.global::<Api>();
        // Queued, not run inside the callback: a command may replace the list the
        // clicked row belongs to.
        api.on_cmd(|name, arg| later(move |v| v.command(&name, &arg)));
        api.on_num(|name, value| later(move |v| v.number(&name, value)));
        api.on_visual_size(|width, height| {
            later(move |v| {
                if let Some(running) = &*v.visual.borrow() {
                    running.set_size(width, height);
                }
            })
        });
        view.ui.global::<Tr>().on_t(|key, _| t(&key).into());
        view.browse()
            .set_tracks(ModelRc::from(view.playlist.clone()));
        view.start();
        view
    }

    pub fn app(&self) -> &App {
        &self.app
    }

    fn browse(&self) -> Browse<'_> {
        self.ui.global::<Browse>()
    }

    fn start(self: &Rc<Self>) {
        let settings = self.app.settings();
        self.ui.set_volume(settings.volume);
        self.ui.set_mini(settings.mini);
        self.show_lookup_tip(settings.lookup_service);
        self.show_status(None);
        self.fetch(|a| a.connection_status(), |v, s| v.show_status(s));
        self.fetch(|a| a.now_playing(), |v, np| v.show_now_playing(np));
        self.fetch(
            |a| a.position(),
            |v, p| {
                if let Some(p) = p {
                    v.show_position(&p);
                }
            },
        );
        self.fetch(|a| a.call_quality(), |v, q| v.show_call_quality(q));
        self.load_genres();
        self.load_playlist(true);
        self.load_artists();
        self.start_prefs();
        self.load_scan();
    }

    /// Runs a command on the command thread, after those given before; an error
    /// is shown.
    pub fn act(&self, f: impl FnOnce(&App) -> Result<(), String> + Send + 'static) {
        self.act_then(f, |_, ()| {});
    }

    pub fn act_then<T: Send + 'static>(
        &self,
        f: impl FnOnce(&App) -> Result<T, String> + Send + 'static,
        then: impl FnOnce(&Rc<View>, T) + Send + 'static,
    ) {
        let _ = self.jobs.send(Box::new(move |app| answer(f(app), then)));
    }

    /// Reads something (or waits for a server) on a thread of its own.
    pub fn fetch<T: Send + 'static>(
        &self,
        f: impl FnOnce(&App) -> Result<T, String> + Send + 'static,
        then: impl FnOnce(&Rc<View>, T) + Send + 'static,
    ) {
        let app = self.app.clone();
        std::thread::spawn(move || answer(f(&app), then));
    }

    pub fn say(&self, text: &str) {
        self.ui.set_toast(text.into());
        self.toast.start(TimerMode::SingleShot, TOAST, || {
            later(|v| v.ui.set_toast("".into()));
        });
    }

    /// Asks before `then`; a dangerous one has a red button.
    fn ask(&self, title: &str, text: &str, button: &str, danger: bool, then: Answered) {
        self.ui.set_confirm_title(title.into());
        self.ui.set_confirm_text(text.into());
        self.ui.set_confirm_button(button.into());
        self.ui.set_confirm_danger(danger);
        self.ui.set_confirm_cancel(t("common.cancel").into());
        self.ui.set_confirm_checked(false);
        *self.question.borrow_mut() = Some(then);
        self.ui.set_confirm_shown(true);
    }

    /// Asks first when a playlist made by hand would be replaced.
    fn replacing(self: &Rc<Self>, then: impl FnOnce(&Rc<View>) + 'static) {
        if self.app.playlist_asks_replace() {
            self.ask(
                &t("playlist.replace_title"),
                &t("playlist.replace_text"),
                &t("playlist.replace_button"),
                false,
                Box::new(then),
            );
        } else {
            then(self);
        }
    }

    pub fn number(self: &Rc<Self>, name: &str, value: f32) {
        match name {
            "volume" => {
                self.ui.set_volume(value);
                self.act(move |a| a.set_volume(value));
            }
            "seek" => {
                if let Some(d) = self.duration.get() {
                    self.ui.set_position(value);
                    self.act(move |a| a.seek((d as f64 * f64::from(value)) as u64));
                }
            }
            _ => self.prefs_number(name, value),
        }
    }

    pub fn command(self: &Rc<Self>, name: &str, arg: &str) {
        let text = arg.to_string();
        match name {
            _ if name.starts_with("visual") => self.visual_command(name),
            "tab" => {
                self.visual.take();
                self.ui.set_tab(arg.into());
                self.watch_usage(arg == "about");
                if arg == "settings" {
                    self.load_devices();
                }
                if arg == "playlist" {
                    self.show_current();
                }
            }
            "toggle" => self.act(|a| a.toggle_pause()),
            "next" => self.act(|a| a.next()),
            "previous" => self.act(|a| a.previous()),
            "ban" => {
                self.ui.set_ban_sure(true);
                self.ban.start(TimerMode::SingleShot, BAN_SURE, || {
                    later(|v| v.ui.set_ban_sure(false));
                });
            }
            "ban-sure" => {
                self.ui.set_ban_sure(false);
                self.act_then(
                    |a| {
                        let song = a.current_song_text()?;
                        a.ban_current().map(|()| song)
                    },
                    |v, song| {
                        if let Some(song) = song {
                            v.say(&tf("player.banned", &[("track", &song)]));
                        }
                    },
                );
            }
            "mini" => {
                self.close_visual();
                let mini = !self.ui.get_mini();
                self.ui.set_mini(mini);
                crate::fit_window(&self.ui, mini);
                self.act(move |a| a.set_mini(mini));
            }
            "mic" => {
                let answer = match arg {
                    "lower" => Answer::Lower,
                    "pause" => Answer::Pause,
                    _ => Answer::Ignore,
                };
                self.act(move |a| a.mic_respond(answer));
            }
            "retry" => {
                self.show_status(None);
                self.act(|a| a.retry_connection());
            }
            "lookup" => self.open_url(|a| a.current_lookup_url()),
            "copy-current" => self.act_then(
                |a| a.current_song_text(),
                |v, text| {
                    if let Some(text) = text {
                        v.copy(&text);
                    }
                },
            ),
            "scan" => self.act(|a| a.start_scan()),
            "dialog" => self.close_dialog(arg == "ok"),
            "pick-filter" => self.show_merge_choices(arg),
            "pick" => self.merge_into(text),
            _ if name.starts_with("genre") || name == "play-all" => self.genre_command(name, text),
            _ if name.starts_with("playlist") => self.playlist_command(name, text),
            _ if name.starts_with("row-") => self.row_command(name, arg),
            _ if self.prefs_command(name, arg) => {}
            _ => self.artist_command(name, text),
        }
    }

    /// Leaves the visualization for the tab it was opened from.
    pub fn close_visual(self: &Rc<Self>) {
        if self.visual.borrow().is_some() {
            if self.ui.get_full() {
                self.set_full(false);
            }
            let from = self.visual_from.borrow().clone();
            self.command("tab", &from);
        }
    }

    fn set_full(&self, full: bool) {
        self.ui.set_full(full);
        self.ui.window().set_fullscreen(full);
    }

    fn visual_command(self: &Rc<Self>, name: &str) {
        if name == "visual" {
            if self.visual.borrow().is_some() {
                return self.close_visual();
            }
            if self.ui.get_mini() {
                self.command("mini", "");
            }
            *self.visual_from.borrow_mut() = self.ui.get_tab().into();
            self.watch_usage(false);
            // Started first: the view tells its size as it appears.
            let running = Running::start(self.app.clone(), self.visual_effect.get());
            *self.visual.borrow_mut() = Some(running);
            self.ui.set_tab("visual".into());
        } else if name == "visual-full" {
            self.set_full(!self.ui.get_full());
        } else if let Some(running) = &*self.visual.borrow() {
            let by = if name == "visual-next" { 1 } else { -1 };
            self.visual_effect.set(running.move_on(by));
        }
        let effect = EFFECTS[self.visual_effect.get()];
        let label = t(&format!("viz.effect_{effect}"));
        self.ui.set_visual_name(label.into());
    }

    fn close_dialog(self: &Rc<Self>, ok: bool) {
        self.ui.set_confirm_shown(false);
        self.ui.set_pick_shown(false);
        self.ui.set_confirm_check("".into());
        self.merging.take();
        if let Some(then) = self.question.take().filter(|_| ok) {
            then(self);
        }
    }

    pub fn copy(&self, text: &str) {
        crate::platform::copy(text);
        self.say(&tf("menu.copied", &[("text", text)]));
    }

    fn open_url(&self, f: impl FnOnce(&App) -> Result<Option<String>, String> + Send + 'static) {
        self.act(|a| f(a)?.map_or(Ok(()), |url| crate::platform::open(&url)));
    }

    // ---- events of the core -------------------------------------------------

    pub fn event(self: &Rc<Self>, name: &str, payload: serde_json::Value) {
        match name {
            "now-playing" => {
                if let Ok(np) = serde_json::from_value::<Option<NowPlaying>>(payload) {
                    crate::shell::now_playing(np.clone());
                    self.show_now_playing(np);
                }
                self.load_playlist(false);
            }
            "position" => {
                if let Ok(Some(p)) = self.app.position() {
                    self.show_position(&p);
                }
            }
            "connection-status" => {
                self.fetch(
                    |a| a.connection_status(),
                    |v, s| {
                        v.tell_problem(s.as_ref());
                        v.show_status(s);
                    },
                );
            }
            "genres-changed" => {
                self.load_genres();
                self.load_artists();
                self.load_lists();
                crate::shell::refresh_genres();
            }
            "libraries-changed" => self.load_libraries(),
            "unreadable-changed" => self.load_unreadable(),
            "scan-progress" => {
                let progress = serde_json::from_value(payload).ok();
                self.show_scan(true, texts::scan_progress_text(progress.as_ref()));
            }
            "scan-done" => {
                let done = serde_json::from_value(payload).unwrap_or_default();
                self.show_scan(false, texts::scan_done_text(&done));
                self.load_libraries();
            }
            "playlist-changed" => self.load_playlist(false),
            "mic-ask" => self.ui.set_mic_asks(payload == true),
            "audio-changed" => self.ui.set_volume(self.app.settings().volume),
            "call-quality" => self.fetch(|a| a.call_quality(), |v, q| v.show_call_quality(q)),
            _ => {}
        }
    }

    fn show_now_playing(&self, np: Option<NowPlaying>) {
        let ui = &self.ui;
        ui.set_loaded(np.is_some());
        ui.set_playing(np.as_ref().is_some_and(|n| !n.paused));
        ui.set_genre(
            np.as_ref()
                .map(|n| n.genre_display.as_str())
                .unwrap_or_default()
                .into(),
        );
        let song = np
            .as_ref()
            .map(|n| texts::track_label(&n.artist, &n.title, n.year));
        let song: SharedString = song.unwrap_or_else(|| "—".into()).into();
        if ui.get_song() != song {
            // The next `position` event fills it in.
            ui.set_position(0.0);
            ui.set_time("".into());
            ui.set_ban_sure(false);
            ui.set_song(song);
        }
        self.duration.set(np.and_then(|n| n.duration_ms));
        ui.set_can_seek(self.duration.get().is_some_and(|d| d > 0));
    }

    fn show_position(&self, p: &PositionPayload) {
        if p.duration_ms.is_some() {
            self.duration.set(p.duration_ms);
        }
        let duration = self.duration.get().filter(|d| *d > 0);
        self.ui.set_can_seek(duration.is_some());
        self.ui
            .set_position(duration.map_or(0.0, |d| p.position_ms as f32 / d as f32));
        self.ui
            .set_time(texts::position_text(p.position_ms, duration).into());
    }

    fn show_status(&self, status: Option<StatusPayload>) {
        let configured = self.app.settings();
        let (text, kind) = match &status {
            Some(s) => (
                texts::conn_status_text(s),
                match s.status {
                    ConnStatus::Ok => 1,
                    ConnStatus::Secondary => 2,
                    _ => 3,
                },
            ),
            None if configured.primary.host.trim().is_empty()
                && configured.libraries.is_empty() =>
            {
                (t("conn.not_set_up"), 0)
            }
            None => (t("conn.connecting"), 0),
        };
        self.ui.set_status(text.into());
        self.ui.set_status_kind(kind);
    }

    /// Says once what is wrong with the connection and offers the way out.
    fn tell_problem(self: &Rc<Self>, status: Option<&StatusPayload>) {
        let Some(status) = status.filter(|s| texts::is_problem(s.status)) else {
            if status.is_some() {
                self.problem.take();
            }
            return;
        };
        let text = texts::conn_problems(status).join("\n");
        // A question already open is not taken away.
        if *self.problem.borrow() == text || self.ui.get_confirm_shown() {
            return;
        }
        *self.problem.borrow_mut() = text.clone();
        let wrong_password = status.status == ConnStatus::Auth;
        let button = if wrong_password {
            "conn.change_password"
        } else {
            "conn.retry"
        };
        let then: Answered = Box::new(move |v| match wrong_password {
            true => v.command("tab", "settings"),
            false => v.command("retry", ""),
        });
        self.ask(&t("conn.problem_title"), &text, &t(button), false, then);
        self.ui.set_confirm_cancel(t("conn.close").into());
    }

    fn load_scan(&self) {
        self.fetch(
            |a| a.scan_status(),
            |v, s| {
                if s.scanning {
                    let progress = serde_json::to_value(s.progress).ok();
                    let progress = progress.and_then(|p| serde_json::from_value(p).ok());
                    v.show_scan(true, texts::scan_progress_text(progress.as_ref()));
                }
            },
        );
    }

    fn show_call_quality(&self, q: Option<CallQuality>) {
        let text = q.map(|q| {
            tf(
                "audio.call_quality",
                &[("device", &q.device), ("khz", &q.khz)],
            )
        });
        // The tip is a tooltip elsewhere; here it follows the note.
        let text = text.map(|text| format!("{text} {}", t("audio.call_quality_tip")));
        self.ui.set_call_quality(text.unwrap_or_default().into());
    }

    fn show_lookup_tip(&self, service: Service) {
        let services = self.app.lookup_services();
        let name = services
            .iter()
            .find(|s| s.id == service && service != Service::None);
        let tip = name.map(|s| tf("player.lookup_hint", &[("service", s.name)]));
        self.ui.set_lookup_tip(tip.unwrap_or_default().into());
    }

    // ---- genres -------------------------------------------------------------

    fn load_genres(&self) {
        self.fetch(
            |a| Ok((a.genres()?, a.scan_status()?.scanning)),
            |v, (genres, scanning)| {
                v.checked
                    .borrow_mut()
                    .retain(|k| genres.iter().any(|g| g.key == *k));
                *v.genres.borrow_mut() = genres;
                v.show_genres(scanning);
            },
        );
    }

    fn show_genres(&self, scanning: bool) {
        let genres = self.genres.borrow();
        let checked = self.checked.borrow();
        let rows: Vec<GenreItem> = texts::genre_rows(&genres, &self.genre_filter.borrow())
            .into_iter()
            .map(|row| match row {
                GenreRow::Heading(name) => GenreItem {
                    heading: true,
                    name: name.into(),
                    ..Default::default()
                },
                GenreRow::Genre { key, name, count } => GenreItem {
                    heading: false,
                    checked: checked.contains(&key),
                    key: key.into(),
                    name: name.into(),
                    count: count.to_string().into(),
                },
            })
            .collect();
        let settings = self.app.settings();
        let configured = !settings.primary.host.trim().is_empty() || !settings.libraries.is_empty();
        let note = match () {
            _ if !rows.is_empty() => String::new(),
            _ if !genres.is_empty() => t("genres.no_match"),
            _ if scanning => t("genres.empty_scanning"),
            _ if configured => t("genres.empty_configured"),
            _ => t("genres.empty_unconfigured"),
        };
        let n = checked.len();
        let label = |key: &str| match n {
            0 => t(key),
            _ => tf(&format!("{key}_n"), &[("n", &n.to_string())]),
        };
        let browse = self.browse();
        browse.set_asks_scan(genres.is_empty() && configured && !scanning);
        browse.set_genre_note(note.into());
        browse.set_checked(n as i32);
        browse.set_play_selected(label("genres.play_selected").into());
        browse.set_add_selected(label("genres.add_selected").into());
        replace(browse.get_genres(), rows, |m| browse.set_genres(m));
    }

    fn genre_command(self: &Rc<Self>, name: &str, arg: String) {
        let selected = || self.checked.borrow().iter().cloned().collect::<Vec<_>>();
        match name {
            "genre-filter" => {
                *self.genre_filter.borrow_mut() = arg;
                self.show_genres(false);
            }
            "genre-check" => {
                let mut checked = self.checked.borrow_mut();
                if !checked.remove(&arg) {
                    checked.insert(arg);
                }
                drop(checked);
                self.show_genres(false);
            }
            "genre-play" => self.play_genres(vec![arg]),
            "genres-play" => self.play_genres(selected()),
            "play-all" => self.play_genres(Vec::new()),
            "genre-add" => self.add_genres(vec![arg]),
            "genres-add" => self.add_genres(selected()),
            "genre-merge" => {
                let genres = self.genres.borrow();
                let Some(genre) = genres.iter().find(|g| g.key == arg) else {
                    return;
                };
                let name = genre.display.clone();
                self.ui
                    .set_pick_title(tf("merge.title", &[("name", &name)]).into());
                *self.merging.borrow_mut() = Some((arg, name));
                drop(genres);
                self.show_merge_choices("");
                self.ui.set_pick_shown(true);
            }
            _ => log::warn!("unknown command {name}"),
        }
    }

    fn play_genres(self: &Rc<Self>, keys: Vec<String>) {
        self.replacing(move |v| v.act(move |a| a.play_genres(keys)));
    }

    fn add_genres(&self, keys: Vec<String>) {
        self.act_then(move |a| a.playlist_add_genres(keys), |v, n| v.say_added(n));
    }

    fn say_added(&self, n: usize) {
        self.say(&tn("playlist.added", n, &[]));
    }

    fn show_merge_choices(&self, query: &str) {
        let merging = self.merging.borrow();
        let Some((from, _)) = merging.as_ref() else {
            return;
        };
        let names = texts::merge_choices(&self.known_genres, &self.genres.borrow(), from, query);
        self.ui.set_pick_items(strings(names));
    }

    fn merge_into(&self, into: String) {
        self.ui.set_pick_shown(false);
        let Some((key, from)) = self.merging.take() else {
            return;
        };
        let name = into.clone();
        self.act_then(
            move |a| a.merge_genre(key, into),
            move |v, ()| {
                v.say(&tf("merge.done", &[("from", &from), ("into", &name)]));
            },
        );
    }

    // ---- playlist -----------------------------------------------------------

    fn filter(&self) -> Option<QueueFilter> {
        let b = self.browse();
        let facets = self.facets.borrow();
        let facets = facets.as_ref();
        // Entry 0 of each list is "all".
        let year = |i: i32| Some(facets?.years.get(usize::try_from(i - 1).ok()?)?.year);
        let genre = usize::try_from(b.get_filter_genre() - 1).ok();
        let filter = QueueFilter {
            text: self.playlist_text.borrow().trim().into(),
            genres: genre
                .and_then(|i| Some(facets?.genres.get(i)?.key.clone()))
                .into_iter()
                .collect(),
            years: match (year(b.get_year_from()), year(b.get_year_to())) {
                (None, None) => None,
                (from, to) => {
                    let (a, z) = (from.unwrap_or(0), to.unwrap_or(9999));
                    Some((a.min(z), a.max(z)))
                }
            },
            unknown_year: b.get_unknown_year(),
        };
        (filter != QueueFilter::default()).then_some(filter)
    }

    /// Reads the playlist's head; `facets`: also the choices of its filters.
    fn load_playlist(&self, facets: bool) {
        let seq = self.playlist_seq.get() + 1;
        self.playlist_seq.set(seq);
        let filter = self.filter();
        self.fetch(
            move |a| a.playlist(0, PAGE, filter),
            move |v, page| {
                if v.playlist_seq.get() == seq {
                    v.show_playlist(page);
                }
            },
        );
        if facets {
            self.fetch(|a| a.playlist_facets(), |v, f| v.show_facets(f));
        }
    }

    fn show_playlist(&self, page: PlaylistPage) {
        let filtered = self.filter().is_some();
        let shown = page.count.to_string();
        let b = self.browse();
        b.set_playlist_title(page.title.into());
        b.set_playlist_count(
            match filtered {
                true => tn("playlist.count_filtered", page.total, &[("shown", &shown)]),
                false => tn("playlist.count", page.total, &[]),
            }
            .into(),
        );
        b.set_filtered(filtered && page.count > 0);
        let note = match (page.total, page.count) {
            (0, _) => t("playlist.empty"),
            (_, 0) => t("playlist.no_match"),
            _ => String::new(),
        };
        b.set_playlist_note(note.into());
        self.current_row.set(page.current_row);
        self.playlist.reset(page.count);
        self.playlist.fill(0, &page.rows);
    }

    fn show_facets(&self, facets: PlaylistFacets) {
        let b = self.browse();
        let mut genres = vec![t("playlist.genres_all")];
        genres.extend(
            facets
                .genres
                .iter()
                .map(|g| format!("{} ({})", g.display, g.count)),
        );
        let years = |first: &str| {
            let mut years = vec![t(first)];
            years.extend(facets.years.iter().map(|y| y.year.to_string()));
            strings(years)
        };
        b.set_years_from(years("playlist.year_from"));
        b.set_years_to(years("playlist.year_to"));
        *self.facets.borrow_mut() = Some(facets);
        b.set_filter_genres(strings(genres));
    }

    pub fn load_wanted_pages(&self) {
        let seq = self.playlist_seq.get();
        for page in self.playlist.take_wanted() {
            let filter = self.filter();
            self.fetch(
                move |a| a.playlist(page * PAGE, PAGE, filter),
                move |v, rows| {
                    if v.playlist_seq.get() == seq {
                        v.playlist.fill(page, &rows.rows);
                    }
                },
            );
        }
    }

    fn show_current(&self) {
        if let Some(row) = self.current_row.get() {
            let b = self.browse();
            b.set_show_index(row as i32);
            b.set_show_rev(b.get_show_rev() + 1);
        }
    }

    fn playlist_command(self: &Rc<Self>, name: &str, arg: String) {
        match name {
            "playlist-filter" => {
                *self.playlist_text.borrow_mut() = arg;
                self.load_playlist(false);
            }
            "playlist-facets" => self.load_playlist(false),
            "playlist-current" => self.show_current(),
            "playlist-randomize" => self.act(|a| a.playlist_randomize()),
            "playlist-play-filtered" => {
                if let Some(filter) = self.filter() {
                    self.replacing(move |v| v.act(move |a| a.playlist_play_filtered(filter)));
                }
            }
            "playlist-new" => self.ask(
                &t("playlist.new_title"),
                &t("playlist.new_text"),
                &t("playlist.new_button"),
                false,
                Box::new(|v| v.act(|a| a.playlist_new())),
            ),
            "playlist-export" => crate::platform::export_playlist(self, self.filter()),
            _ => log::warn!("unknown command {name}"),
        }
    }

    fn row_command(&self, name: &str, arg: &str) {
        let Some((index, id)) = arg
            .split_once(':')
            .and_then(|(i, id)| Some((i.parse::<usize>().ok()?, id.parse::<TrackId>().ok()?)))
        else {
            return;
        };
        match name {
            "row-play" => self.act(move |a| a.playlist_jump(index, id)),
            "row-remove" => self.act(move |a| a.playlist_remove(index, id)),
            "row-up" if index > 0 => self.act(move |a| a.playlist_move(index, index - 1, id)),
            "row-down" => self.act(move |a| {
                let total = a.playlist(0, 1, None)?.total;
                if index + 1 < total {
                    a.playlist_move(index, index + 1, id)?;
                }
                Ok(())
            }),
            _ => {}
        }
    }

    // ---- artists and songs --------------------------------------------------

    fn load_artists(&self) {
        self.fetch(
            |a| a.artists(),
            |v, names| {
                let mut artists = v.artists.borrow_mut();
                if artists.names != names {
                    artists.open.clear();
                    artists.open_albums.clear();
                    artists.names = names;
                }
                drop(artists);
                v.show_artists();
            },
        );
    }

    fn show_artists(&self) {
        let a = self.artists.borrow();
        let query = fold(&a.filter);
        let mut rows = Vec::new();
        let line = |kind: i32, text: String, artist: &str, album: &str| ArtistItem {
            kind,
            text: text.into(),
            artist: artist.into(),
            album: album.into(),
            ..Default::default()
        };
        for name in a
            .names
            .iter()
            .filter(|n| query.is_empty() || fold(n).contains(&query))
        {
            let shown = if name.is_empty() {
                t("artists.unknown")
            } else {
                name.clone()
            };
            let mut row = line(0, shown, name, "");
            let albums = a.open.get(name);
            row.open = albums.is_some();
            rows.push(row);
            for album in albums.into_iter().flatten() {
                let mut row = line(1, texts::album_label(album), name, &album.name);
                let tracks = a.open_albums.get(&(name.clone(), album.name.clone()));
                row.open = tracks.is_some();
                rows.push(row);
                rows.extend(tracks.into_iter().flatten().map(|track| {
                    let text = texts::album_track_label(track, name);
                    song_row(line(2, text, &track.artist, &track.title), track)
                }));
            }
        }
        if let Some(found) = a.songs.as_ref().filter(|s| !s.songs.is_empty()) {
            let (shown, total) = (found.songs.len().to_string(), found.total.to_string());
            let heading = match found.total > found.songs.len() {
                true => tf(
                    "artists.songs_truncated",
                    &[("shown", &shown), ("total", &total)],
                ),
                false => t("artists.songs"),
            };
            rows.push(line(3, heading, "", ""));
            rows.extend(found.songs.iter().map(|track| {
                let text = texts::track_label(&track.artist, &track.title, track.year);
                song_row(line(4, text, &track.artist, &track.title), track)
            }));
        }
        let note = match () {
            _ if !rows.is_empty() => String::new(),
            _ if a.names.is_empty() => t("artists.none"),
            _ => t("artists.no_match"),
        };
        let b = self.browse();
        b.set_artist_note(note.into());
        replace(b.get_artists(), rows, |m| b.set_artists(m));
    }

    fn artist_command(self: &Rc<Self>, name: &str, arg: String) {
        if name == "artist-filter" {
            let empty = arg.trim().is_empty();
            let mut artists = self.artists.borrow_mut();
            artists.filter = arg;
            if empty {
                artists.songs = None;
            }
            drop(artists);
            self.search_seq.set(self.search_seq.get() + 1);
            self.search.start(TimerMode::SingleShot, SEARCH_DELAY, || {
                later(|v| v.search_songs());
            });
            return self.show_artists();
        }
        if name == "artist-lookup" {
            return self.open_url(move |a| a.lookup_url(None, &arg, None));
        }
        let Some(row) = arg
            .parse()
            .ok()
            .and_then(|i| self.browse().get_artists().row_data(i))
        else {
            return log::warn!("unknown command {name}");
        };
        let (artist, album) = (row.artist.to_string(), row.album.to_string());
        let id = row.id.parse::<TrackId>().ok();
        let at = if name.ends_with("-next") {
            AddAt::Next
        } else {
            AddAt::End
        };
        match (name, id) {
            ("artist-open", _) => self.toggle_artist(row.kind, artist, album),
            ("album-play", _) => {
                self.replacing(move |v| v.act(move |a| a.play_album(artist, album)));
            }
            ("album-next" | "album-end", _) => {
                self.act_then(
                    move |a| a.playlist_add_album(artist, album, at),
                    |v, n| {
                        v.say_added(n);
                    },
                );
            }
            ("song-play", Some(id)) => self.act(move |a| a.play_track(id)),
            ("song-next" | "song-end", Some(id)) => {
                self.act_then(move |a| a.playlist_add(vec![id], at), |v, n| v.say_added(n));
            }
            // A song's row carries its title where an album's has the album.
            ("song-copy", _) => {
                self.copy(&fxmp_app::lookup::song_text(&artist, &album, None));
            }
            ("song-lookup", _) => {
                self.open_url(move |a| a.lookup_url(None, &artist, Some(&album)));
            }
            _ => log::warn!("unknown command {name}"),
        }
    }

    fn search_songs(&self) {
        let text = self.artists.borrow().filter.clone();
        if text.trim().is_empty() {
            return;
        }
        let seq = self.search_seq.get();
        self.fetch(
            move |a| a.search_songs(&text),
            move |v, found| {
                if v.search_seq.get() == seq {
                    v.artists.borrow_mut().songs = Some(found);
                    v.show_artists();
                }
            },
        );
    }

    /// Opens or closes an artist (its albums) or an album (its tracks).
    fn toggle_artist(&self, kind: i32, artist: String, album: String) {
        let mut a = self.artists.borrow_mut();
        let key = (artist.clone(), album.clone());
        let was_open = match kind {
            0 => a.open.remove(&artist).is_some(),
            _ => a.open_albums.remove(&key).is_some(),
        };
        drop(a);
        if was_open {
            self.show_artists();
        } else if kind == 0 {
            let name = artist.clone();
            self.fetch(
                move |a| a.albums(artist),
                |v, albums| {
                    v.artists.borrow_mut().open.insert(name, albums);
                    v.show_artists();
                },
            );
        } else {
            self.fetch(
                move |a| a.album_tracks(artist, album),
                |v, tracks| {
                    v.artists.borrow_mut().open_albums.insert(key, tracks);
                    v.show_artists();
                },
            );
        }
    }

    /// The app's language changed: every text is made again.
    pub fn relabel(self: &Rc<Self>) {
        let tr = self.ui.global::<Tr>();
        tr.set_rev(tr.get_rev() + 1);
        log::info!("language: {}", i18n::current());
        self.start();
    }
}

fn answer<T: Send + 'static>(
    result: Result<T, String>,
    then: impl FnOnce(&Rc<View>, T) + Send + 'static,
) {
    later(move |v| match result {
        Ok(value) => then(v, value),
        Err(e) => v.say(&e),
    });
}

fn song_row(mut row: ArtistItem, track: &AlbumTrack) -> ArtistItem {
    row.id = track.id.to_string().into();
    let time = track.duration_ms.map(|d| texts::format_time(d, false));
    row.time = time.unwrap_or_default().into();
    row
}

fn strings(items: Vec<String>) -> ModelRc<SharedString> {
    ModelRc::new(VecModel::from_iter(
        items.into_iter().map(SharedString::from),
    ))
}

/// Puts `rows` into the list's model, keeping the model (and so the scroll
/// position) when there is one.
fn replace<T: Clone + 'static>(model: ModelRc<T>, rows: Vec<T>, set: impl FnOnce(ModelRc<T>)) {
    match model.as_any().downcast_ref::<VecModel<T>>() {
        Some(vec) => vec.set_vec(rows),
        None => set(ModelRc::new(VecModel::from(rows))),
    }
}
