//! Settings, libraries, unreadable files and About.

use std::rc::Rc;
use std::time::Duration;

use fxmp_app::api::{self, LibraryInfo, UnreadableRow};
use fxmp_app::connection::ConnStatus;
use fxmp_app::i18n::{self, t, tf};
use fxmp_app::mic::MicMode;
use fxmp_app::settings::{Library, LibrarySource, ServerConfig, Settings};
use fxmp_core::{LibraryId, DEFAULT_LIBRARY};
use slint::{ComponentHandle, Timer, TimerMode};

use super::{strings, View};
use crate::texts::{self, tn};
use crate::{look, LibraryItem, Look, PairItem, Prefs, ServerItem, UnreadableItem};

const MIC_MODES: [MicMode; 4] = [MicMode::Off, MicMode::Ask, MicMode::Lower, MicMode::Pause];
/// The lowered volume's slider goes to this many percent.
const MIC_MAX: f32 = fxmp_app::mic::MAX_LEVEL as f32;
const USAGE_EVERY: Duration = Duration::from_secs(2);
const LICENSES: &str = include_str!("../../../../ui/third-party-licenses.txt");

/// What the settings views remember beside the controls.
#[derive(Default)]
pub struct PrefsState {
    /// The devices as listed; `None` is the system's default.
    devices: Vec<Option<String>>,
    libraries: Vec<LibraryInfo>,
    /// The library in the form: 0 for a new one.
    editing: LibraryId,
    unreadable: Vec<UnreadableRow>,
    usage: Timer,
}

fn server_item(s: &ServerConfig) -> ServerItem {
    ServerItem {
        enabled: s.enabled,
        host: s.host.as_str().into(),
        share: s.share.as_str().into(),
        root: s.root.as_str().into(),
        username: s.username.as_str().into(),
        password: "".into(),
        domain: s.domain.as_deref().unwrap_or_default().into(),
    }
}

/// The server of a form and the password typed into it.
fn server_of(item: &ServerItem) -> (ServerConfig, Option<String>) {
    let text = |s: &str| s.trim().to_string();
    let server = ServerConfig {
        host: text(&item.host),
        share: text(&item.share),
        root: text(&item.root),
        username: text(&item.username),
        domain: Some(text(&item.domain)).filter(|d| !d.is_empty()),
        enabled: item.enabled,
    };
    let password = Some(item.password.to_string()).filter(|p| !p.is_empty());
    (server, password)
}

fn blank_server() -> ServerItem {
    ServerItem {
        enabled: true,
        ..Default::default()
    }
}

/// What is missing in a server that is on, as the key of its message.
fn missing(which: &str, saved: Option<&ServerConfig>, item: &ServerItem) -> Option<String> {
    let (server, password) = server_of(item);
    let part = match () {
        _ if !server.enabled => return None,
        _ if server.host.is_empty() => "host",
        _ if server.username.is_empty() => "user",
        _ if password.is_none() && api::password_needed(saved, &server) => "password",
        _ => return None,
    };
    Some(format!("settings.missing_{part}_{which}"))
}

impl View {
    fn prefs(&self) -> Prefs<'_> {
        self.ui.global::<Prefs>()
    }

    /// Fills the settings views (at the start and in another language).
    pub(super) fn start_prefs(self: &Rc<Self>) {
        let p = self.prefs();
        let languages = i18n::languages();
        let current = i18n::current();
        let index = languages
            .iter()
            .position(|l| l.code == current)
            .unwrap_or(0);
        p.set_languages(strings(languages.into_iter().map(|l| l.name).collect()));
        p.set_language(index as i32);
        self.show_look();
        let version = env!("CARGO_PKG_VERSION");
        p.set_version(tf("about.version", &[("version", version)]).into());
        let build = [
            ("commit", env!("SMP_GIT_HASH")),
            ("date", env!("SMP_BUILD_DATE")),
        ];
        p.set_build(tf("about.build", &build).into());
        p.set_licenses(strings(LICENSES.lines().map(String::from).collect()));
        self.show_servers();
        self.show_settings();
        self.load_libraries();
        self.load_devices();
        self.load_lists();
        self.load_unreadable();
    }

    fn show_servers(&self) {
        let (p, s) = (self.prefs(), self.app.settings());
        p.set_primary(server_item(&s.primary));
        p.set_use_secondary(s.secondary.is_some());
        p.set_secondary(s.secondary.as_ref().map_or_else(blank_server, server_item));
        p.set_primary_result("".into());
        p.set_secondary_result("".into());
        p.set_save_result("".into());
    }

    /// Shows the settings that take effect at once.
    fn show_settings(&self) {
        let (p, s) = (self.prefs(), self.app.settings());
        let secs = s.crossfade_secs.clamp(1, 10);
        p.set_crossfade(s.crossfade_enabled);
        p.set_crossfade_value(f32::from(secs - 1) / 9.0);
        p.set_crossfade_label(tf("settings.seconds", &[("n", &secs.to_string())]).into());
        p.set_normalize(s.normalize);
        p.set_fill_speakers(s.fill_speakers);
        p.set_resume(s.resume_autoplay);
        p.set_notify(s.notify);
        p.set_autostart(s.autostart);
        p.set_close_to_tray(s.close_to_tray);
        let mode = MIC_MODES.iter().position(|m| *m == s.mic_duck).unwrap_or(0);
        p.set_mic_mode(mode as i32);
        p.set_mic_value(f32::from(s.mic_level) / MIC_MAX);
        p.set_mic_label(tf("settings.mic_level", &[("n", &s.mic_level.to_string())]).into());
        p.set_mic_apps(s.mic_apps.into());
        let services = self.app.lookup_services();
        let service = services
            .iter()
            .position(|x| x.id == s.lookup_service)
            .unwrap_or(0);
        let name = |x: &api::LookupServiceInfo| match x.id {
            fxmp_app::lookup::Service::None => t("settings.lookup_none"),
            _ => x.name.to_string(),
        };
        p.set_services(strings(services.iter().map(name).collect()));
        p.set_service(service as i32);
        self.show_lookup_tip(s.lookup_service);
    }

    pub(super) fn load_devices(&self) {
        self.fetch(
            |a| a.devices(),
            |v, names| {
                let saved = v.app.settings().device;
                let mut choices = vec![(None, t("settings.device_default"))];
                choices.extend(names.iter().map(|n| (Some(n.clone()), n.clone())));
                if let Some(name) = saved.as_ref().filter(|s| !names.contains(s)) {
                    let label = tf("settings.device_missing", &[("name", name)]);
                    choices.push((Some(name.clone()), label));
                }
                let index = choices.iter().position(|(d, _)| *d == saved).unwrap_or(0);
                let (devices, labels) = choices.into_iter().unzip();
                v.prefs_state.borrow_mut().devices = devices;
                v.prefs().set_devices(strings(labels));
                v.prefs().set_device(index as i32);
            },
        );
    }

    pub(super) fn load_libraries(&self) {
        self.fetch(
            |a| a.libraries(),
            |v, libraries| {
                let items = libraries.iter().map(|info| {
                    let lib = &info.library;
                    let (kind, location) = match &lib.source {
                        LibrarySource::Smb { primary, .. } if primary.host.trim().is_empty() => {
                            ("libraries.type_smb", t("conn.not_set_up"))
                        }
                        LibrarySource::Smb { .. } => ("libraries.type_smb", info.location.clone()),
                        LibrarySource::Local { .. } => {
                            ("libraries.type_local", info.location.clone())
                        }
                    };
                    let tracks = tn("libraries.tracks", info.tracks, &[]);
                    LibraryItem {
                        id: lib.id.to_string().into(),
                        name: texts::library_name(lib.id, &lib.name, Some(&lib.source)).into(),
                        info: format!("{} · {location} · {tracks}", t(kind)).into(),
                        enabled: lib.enabled,
                        main: lib.id == DEFAULT_LIBRARY,
                    }
                });
                let items: Vec<LibraryItem> = items.collect();
                v.prefs()
                    .set_libraries(slint::ModelRc::new(slint::VecModel::from(items)));
                v.prefs_state.borrow_mut().libraries = libraries;
            },
        );
    }

    /// The banned tracks and the merges.
    pub(super) fn load_lists(&self) {
        self.fetch(
            |a| Ok((a.banned()?, a.merges()?)),
            |v, (banned, merges)| {
                let banned = banned.iter().map(|b| PairItem {
                    id: b.id.to_string().into(),
                    text: match texts::track_label(&b.artist, &b.title, b.year) {
                        label if label == "—" => b.rel_path.as_str().into(),
                        label => label.into(),
                    },
                });
                let merges = merges.iter().map(|m| PairItem {
                    id: m.from_key.as_str().into(),
                    text: format!("{} → {}", m.from, m.into).into(),
                });
                let p = v.prefs();
                p.set_banned(slint::ModelRc::new(slint::VecModel::from_iter(banned)));
                p.set_merges(slint::ModelRc::new(slint::VecModel::from_iter(merges)));
            },
        );
    }

    pub(super) fn load_unreadable(&self) {
        self.fetch(
            |a| a.unreadable(),
            |v, rows| {
                let label = match rows.len() {
                    0 => t("tabs.unreadable"),
                    n => tf("tabs.unreadable_n", &[("n", &n.to_string())]),
                };
                v.ui.set_unreadable_tab(label.into());
                let items = rows.iter().map(|r| {
                    let mut info = vec![texts::reason_text(r.code.as_deref())];
                    info.push(tn("unreadable.fails", r.fail_count as usize, &[]));
                    info.extend(r.excluded.then(|| t("unreadable.excluded")));
                    let label = texts::track_label(&r.artist, &r.title, r.year);
                    let file = r.path.rsplit('/').next().unwrap_or(&r.path);
                    UnreadableItem {
                        id: r.id.to_string().into(),
                        name: if label == "—" {
                            file.into()
                        } else {
                            label.into()
                        },
                        path: r.url.as_str().into(),
                        info: info.join(" · ").into(),
                    }
                });
                let items: Vec<UnreadableItem> = items.collect();
                v.prefs()
                    .set_unreadable(slint::ModelRc::new(slint::VecModel::from(items)));
                v.prefs_state.borrow_mut().unreadable = rows;
            },
        );
    }

    /// The memory and processor figures are read only while About is open.
    pub(super) fn watch_usage(&self, on: bool) {
        let state = self.prefs_state.borrow();
        if !on {
            return state.usage.stop();
        }
        let show = || {
            super::later(|v| {
                let text = fxmp_app::usage::text().unwrap_or_default();
                v.prefs().set_usage(text.into());
            });
        };
        show();
        state.usage.start(TimerMode::Repeated, USAGE_EVERY, show);
    }

    pub(super) fn show_scan(&self, scanning: bool, text: String) {
        self.prefs().set_scanning(scanning);
        self.prefs().set_scan_text(text.into());
    }

    pub(super) fn prefs_number(&self, name: &str, value: f32) {
        if name == "crossfade" {
            let secs = 1 + (value * 9.0).round() as u8;
            let on = self.prefs().get_crossfade();
            self.change(move |a| a.set_crossfade(on, secs));
        } else {
            // In steps of 5 %.
            let level = (value * MIC_MAX / 5.0).round() as u8 * 5;
            self.change(move |a| {
                let s = a.settings();
                a.set_mic(s.mic_duck, level, s.mic_apps)
            });
        }
    }

    /// Changes a setting and shows what is set now, also when it failed.
    fn change(&self, f: impl FnOnce(&fxmp_app::App) -> Result<(), String> + Send + 'static) {
        self.act_then(
            |a| Ok(f(a)),
            |v, result| {
                v.show_settings();
                if let Err(e) = result {
                    v.say(&e);
                }
            },
        );
    }

    fn show_look(&self) {
        let folder = self.app.data_dir();
        let shown = self.ui.global::<Look>();
        shown.set_sliders(look::load(folder, "sliders", &look::SLIDERS) as i32);
        shown.set_skin(look::load(folder, "skin", &look::SKINS) as i32);
    }

    fn choose_look(&self, key: &str, name: Option<&&str>) {
        if let Some(name) = name {
            if let Err(e) = look::save(self.app.data_dir(), key, name) {
                self.say(&e.to_string());
            }
        }
        self.show_look();
    }

    /// Whether `name` was a command of these views.
    pub(super) fn prefs_command(self: &Rc<Self>, name: &str, arg: &str) -> bool {
        let on = !arg.is_empty();
        let text = arg.to_string();
        let index = arg.parse::<usize>().unwrap_or(0);
        match name {
            "set-language" => {
                if let Some(language) = i18n::languages().into_iter().nth(index) {
                    self.act(move |a| a.set_language(language.code));
                }
            }
            "set-device" => {
                let device = self.prefs_state.borrow().devices.get(index).cloned();
                if let Some(device) = device {
                    self.change(move |a| a.set_device(device));
                }
            }
            "set-crossfade" => {
                self.change(move |a| a.set_crossfade(on, a.settings().crossfade_secs));
            }
            "set-normalize" => self.change(move |a| a.set_normalize(on)),
            "set-fill" => self.change(move |a| a.set_fill_speakers(on)),
            "set-resume" => self.change(move |a| a.set_resume_autoplay(on)),
            "set-sliders" => self.choose_look("sliders", look::SLIDERS.get(index)),
            "set-skin" => self.choose_look("skin", look::SKINS.get(index)),
            "set-notify" => self.change(move |a| a.set_notify(on)),
            "set-autostart" => self.change(move |a| a.set_autostart(on)),
            "set-close-to-tray" => self.change(move |a| a.set_close_to_tray(on)),
            "set-mic-mode" => {
                let mode = MIC_MODES.get(index).copied().unwrap_or_default();
                self.change(move |a| {
                    let s = a.settings();
                    a.set_mic(mode, s.mic_level, s.mic_apps)
                });
            }
            // Not shown again: that would move the caret while typing.
            "set-mic-apps" => self.act(move |a| {
                let s = a.settings();
                a.set_mic(s.mic_duck, s.mic_level, text)
            }),
            "set-service" => {
                if let Some(service) = self.app.lookup_services().get(index).map(|s| s.id) {
                    self.change(move |a| a.set_lookup_service(service));
                }
            }
            "test-server" => self.test_server(text),
            "save-servers" => self.save_servers(),
            "scan-cancel" => self.act(|a| a.cancel_scan()),
            "unban" => {
                if let Ok(id) = arg.parse() {
                    self.act_then(move |a| a.unban(id), |v, ()| v.load_lists());
                }
            }
            "unmerge" => self.act_then(move |a| a.unmerge_genre(text), |v, ()| v.load_lists()),
            "reset" => self.ask_reset(),
            "clear" => self.ask(
                &t("settings.clear_title"),
                &t("settings.clear_text"),
                &t("settings.clear_button"),
                true,
                Box::new(|v| {
                    v.fetch(
                        |a| a.clear_library(),
                        |v, ()| v.say(&t("settings.clear_done")),
                    );
                }),
            ),
            "github" => {
                if let Err(e) = crate::platform::open(fxmp_app::lookup::PROJECT_URL) {
                    self.say(&e);
                }
            }
            "unreadable-copy" => {
                crate::platform::copy(arg);
                self.say(&t("unreadable.copied"));
            }
            "unreadable-copy-all" => {
                let lines: Vec<String> = self
                    .prefs_state
                    .borrow()
                    .unreadable
                    .iter()
                    .map(copy_line)
                    .collect();
                crate::platform::copy(&lines.join("\n"));
                self.say(&t("unreadable.copied"));
            }
            "unreadable-retry" | "unreadable-retry-all" => {
                let id = arg.parse().ok();
                if id.is_some() || name.ends_with("all") {
                    self.act(move |a| a.retry_unreadable(id));
                }
            }
            _ if name.starts_with("library-") => self.library_command(name, arg),
            _ => return false,
        }
        true
    }

    fn ask_reset(self: &Rc<Self>) {
        let text = format!(
            "{}\n\n{}",
            t("settings.reset_text"),
            t("settings.reset_keep_servers")
        );
        self.ui.set_confirm_check(t("settings.reset_forget").into());
        self.ask(
            &t("settings.reset_title"),
            &text,
            &t("settings.reset_button"),
            true,
            Box::new(|v| {
                let forget = v.ui.get_confirm_checked();
                v.fetch(
                    move |a| a.reset_settings(forget),
                    |v, _| {
                        v.start();
                        v.say(&t("settings.reset_done"));
                    },
                );
            }),
        );
    }

    fn save_servers(&self) {
        let p = self.prefs();
        let old = self.app.settings();
        let (primary, second) = (p.get_primary(), p.get_secondary());
        let with_backup = p.get_use_secondary();
        let wrong = missing("primary", Some(&old.primary), &primary).or_else(|| {
            let saved = old.secondary.as_ref();
            with_backup
                .then(|| missing("secondary", saved, &second))
                .flatten()
        });
        if let Some(key) = wrong {
            return p.set_save_result(t(&key).into());
        }
        let (primary, primary_password) = server_of(&primary);
        let (second, second_password) = server_of(&second);
        let form = Settings {
            primary,
            secondary: with_backup.then_some(second),
            ..old
        };
        p.set_save_result("…".into());
        self.act_then(
            move |a| Ok(a.save_settings(form, primary_password, second_password)),
            |v, result| match result {
                Ok(()) => {
                    v.show_servers();
                    v.load_libraries();
                    v.prefs().set_save_result(t("settings.saved").into());
                }
                Err(e) => v.prefs().set_save_result(e.into()),
            },
        );
    }

    fn test_server(&self, which: String) {
        let p = self.prefs();
        let form = match which.as_str() {
            "primary" => p.get_primary(),
            "secondary" => p.get_secondary(),
            "edit-primary" => p.get_edit_primary(),
            _ => p.get_edit_secondary(),
        };
        let (server, password) = server_of(&form);
        if server.host.is_empty() || server.username.is_empty() {
            return self.show_test(&which, &t("settings.test_missing"));
        }
        self.show_test(&which, &t("settings.testing"));
        let library = which
            .starts_with("edit-")
            .then(|| self.prefs_state.borrow().editing);
        let slot = which.trim_start_matches("edit-").to_string();
        self.fetch(
            move |a| Ok(a.test_connection(library, slot, Some(server), password)),
            move |v, result| {
                let text = match result {
                    Ok(ConnStatus::Ok) => t("settings.test_ok"),
                    Ok(status) => texts::conn_message(status),
                    Err(e) => e,
                };
                v.show_test(&which, &text);
            },
        );
    }

    fn show_test(&self, which: &str, text: &str) {
        let p = self.prefs();
        match which {
            "primary" => p.set_primary_result(text.into()),
            "secondary" => p.set_secondary_result(text.into()),
            "edit-primary" => p.set_edit_primary_result(text.into()),
            _ => p.set_edit_secondary_result(text.into()),
        }
    }

    // ---- libraries ----------------------------------------------------------

    fn library_command(self: &Rc<Self>, name: &str, arg: &str) {
        let id = arg.parse::<LibraryId>().unwrap_or(0);
        let library = || {
            let state = self.prefs_state.borrow();
            state.libraries.iter().find(|l| l.library.id == id).cloned()
        };
        let p = self.prefs();
        match name {
            "library-on" | "library-off" => {
                let on = name == "library-on";
                self.act_then(
                    move |a| Ok(a.set_library_enabled(id, on)),
                    |v, result| {
                        v.load_libraries();
                        if let Err(e) = result {
                            v.say(&e);
                        }
                    },
                );
            }
            "library-new" => self.edit_library(None, arg == "local"),
            "library-edit" => {
                if let Some(info) = library() {
                    let local = matches!(info.library.source, LibrarySource::Local { .. });
                    self.edit_library(Some(info.library), local);
                }
            }
            "library-cancel" => p.set_editing(false),
            "library-remove" => {
                let Some(info) = library() else {
                    return;
                };
                let lib = &info.library;
                let name = texts::library_name(id, &lib.name, Some(&lib.source));
                let tracks = tn("libraries.tracks", info.tracks, &[]);
                self.ask(
                    &tf("libraries.remove_title", &[("name", &name)]),
                    &tf("libraries.remove_text", &[("tracks", &tracks)]),
                    &t("libraries.remove_button"),
                    true,
                    Box::new(move |v| {
                        v.fetch(
                            move |a| a.remove_library(id),
                            |v, ()| {
                                v.load_libraries();
                                v.say(&t("libraries.removed"));
                            },
                        );
                    }),
                );
            }
            "library-choose" => crate::platform::pick_folder(self, |v, path| {
                v.prefs().set_edit_path(path.into());
                v.prefs().set_edit_result("".into());
            }),
            "library-test-folder" => {
                let path = p.get_edit_path().trim().to_string();
                self.fetch(
                    move |a| a.test_folder(path),
                    |v, status| {
                        let text = match status {
                            ConnStatus::Ok => t("libraries.folder_ok"),
                            status => texts::conn_message(status),
                        };
                        v.prefs().set_edit_result(text.into());
                    },
                );
            }
            "library-save" => self.save_library(),
            _ => log::warn!("unknown command {name}"),
        }
    }

    fn edit_library(&self, library: Option<Library>, local: bool) {
        let p = self.prefs();
        let title = match &library {
            Some(l) => {
                let name = texts::library_name(l.id, &l.name, Some(&l.source));
                tf("libraries.editing", &[("name", &name)])
            }
            None if local => t("libraries.new_local"),
            None => t("libraries.new_smb"),
        };
        self.prefs_state.borrow_mut().editing = library.as_ref().map_or(0, |l| l.id);
        p.set_edit_title(title.into());
        p.set_edit_local(local);
        p.set_edit_name(
            library
                .as_ref()
                .map(|l| l.name.as_str())
                .unwrap_or_default()
                .into(),
        );
        p.set_edit_on(library.as_ref().is_none_or(|l| l.enabled));
        let (mut path, mut first, mut second) = (String::new(), blank_server(), None);
        match library.map(|l| l.source) {
            Some(LibrarySource::Local { path: saved }) => path = saved,
            Some(LibrarySource::Smb { primary, secondary }) => {
                first = server_item(&primary);
                second = secondary.as_ref().map(server_item);
            }
            None => {}
        }
        p.set_edit_path(path.into());
        p.set_edit_primary(first);
        p.set_edit_use_secondary(second.is_some());
        p.set_edit_secondary(second.unwrap_or_else(blank_server));
        p.set_edit_primary_result("".into());
        p.set_edit_secondary_result("".into());
        p.set_edit_result("".into());
        p.set_editing(true);
    }

    fn save_library(&self) {
        let p = self.prefs();
        let (primary, primary_password) = server_of(&p.get_edit_primary());
        let (second, second_password) = server_of(&p.get_edit_secondary());
        let source = if p.get_edit_local() {
            LibrarySource::Local {
                path: p.get_edit_path().trim().into(),
            }
        } else {
            let secondary = p.get_edit_use_secondary().then_some(second);
            LibrarySource::Smb { primary, secondary }
        };
        let library = Library {
            id: self.prefs_state.borrow().editing,
            name: p.get_edit_name().trim().into(),
            enabled: p.get_edit_on(),
            source,
        };
        self.act_then(
            move |a| Ok(a.save_library(library, primary_password, second_password)),
            |v, result| match result {
                Ok(_) => {
                    v.prefs().set_editing(false);
                    v.show_servers();
                    v.load_libraries();
                    v.say(&t("libraries.saved"));
                }
                Err(e) => v.prefs().set_edit_result(e.into()),
            },
        );
    }
}

/// "Copy all": "url<TAB>reason (message)".
fn copy_line(row: &UnreadableRow) -> String {
    let reason = texts::reason_text(row.code.as_deref());
    match row.message.as_deref().filter(|m| !m.is_empty()) {
        Some(message) => format!("{}\t{reason} ({message})", row.url),
        None => format!("{}\t{reason}", row.url),
    }
}
