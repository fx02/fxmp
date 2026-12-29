//! Debug builds only: `FXMP_NATIVE_DO` drives the window without touching it, for
//! pictures of its views: steps apart by `;`, each a command (`name=argument`),
//! `wait=<ms>` or `snap=<file.bmp>`; `quit` ends the app.

use std::io::Write;
use std::time::Duration;

use slint::ComponentHandle;

use crate::view::{later, View};

pub fn start() {
    let Ok(script) = std::env::var("FXMP_NATIVE_DO") else {
        return;
    };
    std::thread::spawn(move || {
        for step in script.split(';') {
            let (name, arg) = step.split_once('=').unwrap_or((step, ""));
            if name == "wait" {
                std::thread::sleep(Duration::from_millis(arg.parse().unwrap_or(1000)));
                continue;
            }
            let (name, arg) = (name.to_string(), arg.to_string());
            later(move |v| match name.as_str() {
                "snap" => snap(v, &arg).unwrap_or_else(|e| log::error!("snap: {e}")),
                "quit" => drop(slint::quit_event_loop()),
                _ => v.command(&name, &arg),
            });
        }
    });
}

/// The window's picture as a 32-bit BMP.
fn snap(view: &View, path: &str) -> Result<(), Box<dyn std::error::Error>> {
    let picture = view.ui.window().take_snapshot()?;
    let (w, h) = (picture.width(), picture.height());
    let mut out = Vec::new();
    out.extend(b"BM");
    out.extend((54 + w * h * 4).to_le_bytes());
    out.extend([0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0]);
    out.extend(w.to_le_bytes());
    // Negative: the first row is the top one.
    out.extend((-(h as i32)).to_le_bytes());
    out.extend([1, 0, 32, 0]);
    out.extend([0; 24]);
    out.extend(picture.as_slice().iter().flat_map(|p| [p.b, p.g, p.r, 255]));
    std::fs::File::create(path)?.write_all(&out)?;
    Ok(())
}
