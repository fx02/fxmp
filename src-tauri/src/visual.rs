//! The visualization's side in Rust: the samples being heard, sent to the page
//! about 30 times a second while it asks for them and the window can be seen.
//! The page (`ui/visual.mjs`) draws only while they arrive.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use fxmp_app::api::CmdResult;
use fxmp_app::visual::Visual;
use tauri::ipc::{Channel, Response};
use tauri::{AppHandle, Manager, WebviewWindow};

use crate::state;

const EVERY: Duration = Duration::from_millis(33);
/// How often the window is looked at: hidden, minimized or covered.
const LOOK_EVERY: Duration = Duration::from_millis(300);

/// The stream that runs; a newer one or [`visual_stop`] ends the one before.
static STREAM: AtomicU64 = AtomicU64::new(0);

/// Sends 2048 bytes a time: 1024 samples of the left channel, then of the right
/// one, as a Web Audio analyser gives them (128 is silence).
#[tauri::command(rename_all = "snake_case")]
pub fn visual_start(
    app: AppHandle,
    window: WebviewWindow,
    samples: Channel<Response>,
) -> CmdResult<()> {
    let mine = STREAM.fetch_add(1, Ordering::SeqCst) + 1;
    std::thread::Builder::new()
        .name("visual".into())
        .spawn(move || stream(&app, &window, &samples, mine))
        .map(drop)
        .map_err(|e| e.to_string())
}

#[tauri::command(rename_all = "snake_case")]
pub fn visual_stop() {
    STREAM.fetch_add(1, Ordering::SeqCst);
}

fn stream(app: &AppHandle, window: &WebviewWindow, samples: &Channel<Response>, mine: u64) {
    let st = app.state::<state::Shared>();
    // Listening costs the player a little: not while the window is out of sight.
    let mut visual: Option<Visual> = None;
    let mut looked: Option<Instant> = None;
    while STREAM.load(Ordering::SeqCst) == mine {
        if looked.is_none_or(|at| at.elapsed() >= LOOK_EVERY) {
            looked = Some(Instant::now());
            if !in_sight(window) {
                visual = None;
                std::thread::sleep(LOOK_EVERY);
                continue;
            }
        }
        let started = Instant::now();
        let bytes = visual
            .get_or_insert_with(|| Visual::new(st.player.tap()))
            .bytes();
        if samples.send(Response::new(bytes)).is_err() {
            break;
        }
        std::thread::sleep(EVERY.saturating_sub(started.elapsed()));
    }
}

/// Android: the page itself knows when it is out of sight.
#[cfg(mobile)]
fn in_sight(_: &WebviewWindow) -> bool {
    true
}

#[cfg(desktop)]
fn in_sight(window: &WebviewWindow) -> bool {
    window.is_visible().unwrap_or(true)
        && !window.is_minimized().unwrap_or(false)
        && !covered(window)
}

#[cfg(all(desktop, not(windows)))]
fn covered(_: &WebviewWindow) -> bool {
    false
}

/// Whether other windows are over all of a grid of points of this one. The WebView
/// goes on drawing under them.
#[cfg(windows)]
fn covered(window: &WebviewWindow) -> bool {
    use windows_sys::Win32::Foundation::{POINT, RECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetAncestor, GetWindowRect, WindowFromPoint, GA_ROOT,
    };
    const GRID: i32 = 4;
    let Ok(handle) = window.hwnd() else {
        return false;
    };
    let own = handle.0;
    let mut r = RECT {
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
    };
    // SAFETY: plain queries with a valid out pointer; a window handle that is gone
    // makes them fail, not misbehave.
    unsafe {
        if GetWindowRect(own, &mut r) == 0 {
            return false;
        }
        for i in 0..GRID * GRID {
            let point = POINT {
                x: r.left + (r.right - r.left) * (2 * (i % GRID) + 1) / (2 * GRID),
                y: r.top + (r.bottom - r.top) * (2 * (i / GRID) + 1) / (2 * GRID),
            };
            if GetAncestor(WindowFromPoint(point), GA_ROOT) == own {
                return false;
            }
        }
    }
    true
}

/// The picture over the whole screen, or back in its view. On Android the system
/// bars go and the screen stays on.
#[tauri::command(rename_all = "snake_case")]
pub async fn visual_fullscreen(app: AppHandle, window: WebviewWindow, on: bool) -> CmdResult<()> {
    #[cfg(desktop)]
    {
        let _ = app;
        // The page fills the window anyway; that is enough for a script's picture.
        if crate::debug_edge() {
            return Ok(());
        }
        window.set_fullscreen(on).map_err(|e| e.to_string())
    }
    #[cfg(mobile)]
    {
        let _ = window;
        crate::mobile::native::immersive(&app, on)
    }
}
