//! "Microphone in use": lowers or pauses the music while some app uses the
//! microphone (a call, a meeting), or asks which (a notification and a bar in the
//! window), and undoes it once the microphone is free.
//! Nothing is recorded and no microphone permission is needed: the system is only
//! asked whether its input is in use (macOS: the default input device is running,
//! the signal of the orange dot; Windows: the microphone consent store, the signal
//! of its microphone icon).

use std::time::Instant;

use fxmp_core::audio::player::Command;
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_notification::NotificationExt;

use crate::commands::{pause_now, play_pause_now};
use crate::i18n;
use crate::state::{self, lock, AppState};

pub use fxmp_app::mic::*;

/// Shared by the watching thread and the window's answer.
static DUCKER: std::sync::Mutex<Ducker> = std::sync::Mutex::new(Ducker::new());

fn playing(st: &AppState) -> bool {
    lock(&st.engine).loaded() && !st.paused.load(std::sync::atomic::Ordering::SeqCst)
}

fn apply(app: &AppHandle, st: &AppState, act: Act) {
    match act {
        Act::Lower => st
            .player
            .send(Command::SetDuck(level(st.settings.get().mic_level))),
        Act::Restore => st.player.send(Command::SetDuck(1.0)),
        Act::Pause => pause_now(st),
        Act::Resume => play_pause_now(app, st, Command::Resume),
        Act::Ask => {
            let _ = app.emit("mic-ask", true);
            let shown = app
                .notification()
                .builder()
                .title(i18n::t("mic.ask_title"))
                .body(i18n::t("mic.ask_body"))
                .show();
            if let Err(e) = shown {
                log::warn!("notification: {e}");
            }
        }
        Act::Withdraw => {
            let _ = app.emit("mic-ask", false);
        }
    }
}

/// A new level while lowered applies at once.
pub fn level_changed(st: &AppState, percent: u8) {
    if lock(&DUCKER).lowered() {
        st.player.send(Command::SetDuck(level(percent)));
    }
}

/// The window's answer (the bar's Lower / Pause / Ignore).
pub fn respond(app: &AppHandle, answer: Answer) {
    let st = app.state::<state::Shared>();
    let act = lock(&DUCKER).answer(answer, playing(&st));
    let _ = app.emit("mic-ask", false);
    if let Some(act) = act {
        log::info!("microphone: answered {answer:?}");
        apply(app, &st, act);
    }
}

/// Checks the microphone in the background for the app's lifetime.
pub fn start(app: &AppHandle) {
    let app = app.clone();
    let spawned = std::thread::Builder::new()
        .name("mic-watch".into())
        .spawn(move || {
            let mut unknown_logged = false;
            loop {
                std::thread::sleep(POLL);
                let st = app.state::<state::Shared>();
                let settings = st.settings.get();
                let mode = settings.mic_duck;
                if mode == MicMode::Off && !lock(&DUCKER).active() {
                    continue;
                }
                let mic = match in_use(&app_filter(&settings.mic_apps)) {
                    Some(m) => m,
                    None => {
                        if !unknown_logged {
                            log::info!("microphone use cannot be told here");
                            unknown_logged = true;
                        }
                        false
                    }
                };
                let acts = lock(&DUCKER).step(mode, mic, playing(&st), Instant::now());
                for act in acts {
                    log::info!(
                        "microphone {}: {act:?}",
                        if mic { "in use" } else { "free" }
                    );
                    apply(&app, &st, act);
                }
            }
        });
    if let Err(e) = spawned {
        log::warn!("cannot watch the microphone: {e}");
    }
}

