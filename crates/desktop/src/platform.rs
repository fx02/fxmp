//! What the operating system does for the window: the clipboard, the browser,
//! file dialogs.

use std::rc::Rc;

use fxmp_app::i18n::{t, tf};
use fxmp_app::playlist::QueueFilter;

use slint::ComponentHandle;

use crate::view::View;

pub fn copy(text: &str) {
    if let Err(e) = arboard::Clipboard::new().and_then(|mut c| c.set_text(text)) {
        log::warn!("clipboard: {e}");
    }
}

/// Opens a web address in the browser.
pub fn open(url: &str) -> Result<(), String> {
    open::that_detached(url).map_err(|e| tf("err.open_browser", &[("error", &e.to_string())]))
}

/// A system notification (Windows; elsewhere the app runs for development only).
pub fn notify(title: &str, body: &str) {
    #[cfg(windows)]
    crate::windows::notify(title, body);
    #[cfg(not(windows))]
    log::info!("notification: {title} | {body}");
}

/// "Choose folder…": `then` gets the folder; nothing happens when none is chosen.
pub fn pick_folder(view: &Rc<View>, then: impl FnOnce(&Rc<View>, String) + 'static) {
    let asked = rfd::AsyncFileDialog::new()
        .set_parent(&view.ui.window().window_handle())
        .set_title(t("libraries.choose_folder_title"))
        .pick_folder();
    let view = Rc::downgrade(view);
    let _ = slint::spawn_local(async move {
        if let (Some(folder), Some(view)) = (asked.await, view.upgrade()) {
            then(&view, folder.path().to_string_lossy().into_owned());
        }
    });
}

/// "Export…": asks where to, then writes the playlist (what the filter leaves).
pub fn export_playlist(view: &Rc<View>, filter: Option<QueueFilter>) {
    view.fetch(
        |a| a.playlist_export_hint(),
        move |v, hint| {
            let mut dialog = rfd::AsyncFileDialog::new()
                .set_parent(&v.ui.window().window_handle())
                .set_title(t("playlist.export_title"))
                .add_filter("m3u8", &["m3u8"])
                .set_file_name(format!("{}.m3u8", hint.file_stem));
            if let Some(dir) = hint.default_dir {
                dialog = dialog.set_directory(dir);
            }
            let asked = dialog.save_file();
            let _ = slint::spawn_local(async move {
                let Some(file) = asked.await else {
                    return;
                };
                let path = file.path().to_path_buf();
                crate::view::later(move |v| {
                    v.act_then(
                        move |a| a.playlist_export(path, filter),
                        |v, done| {
                            v.say(&crate::texts::tn(
                                "playlist.exported",
                                done.count,
                                &[("path", &done.path)],
                            ));
                        },
                    );
                });
            });
        },
    );
}
