//! The commands of the web UI (the names and arguments of src-tauri's) over [`App`].

use fxmp_app::api::{self, CmdResult};
use fxmp_app::lookup::PROJECT_URL;
use fxmp_app::{i18n, App};
use serde::de::DeserializeOwned;
use serde_json::{json, Value};

/// Argument `name`; a missing one is `null` (an `Option` that is `None`).
fn arg<T: DeserializeOwned>(args: &Value, name: &str) -> CmdResult<T> {
    serde_json::from_value(args.get(name).cloned().unwrap_or_default())
        .map_err(|e| format!("{name}: {e}"))
}

pub fn call(app: &App, name: &str, args: &Value) -> CmdResult<Value> {
    macro_rules! a {
        ($name:literal) => {
            arg(args, $name)?
        };
    }
    macro_rules! ok {
        ($value:expr) => {
            serde_json::to_value($value).map_err(|e| e.to_string())
        };
    }
    match name {
        "get_settings" => ok!(app.settings()),
        "save_settings" => ok!(app.save_settings(
            a!("settings"),
            a!("primary_password"),
            a!("secondary_password")
        )?),
        "test_folder" => ok!(app.test_folder(a!("path"))?),
        "get_libraries" => ok!(app.libraries()?),
        "save_library" => ok!(app.save_library(
            a!("library"),
            a!("primary_password"),
            a!("secondary_password")
        )?),
        "set_library_enabled" => ok!(app.set_library_enabled(a!("id"), a!("enabled"))?),
        "remove_library" => ok!(app.remove_library(a!("id"))?),
        "retry_connection" => ok!(app.retry_connection()?),
        "get_connection_status" => ok!(app.connection_status()?),
        "test_connection" => {
            ok!(app.test_connection(a!("library"), a!("which"), a!("server"), a!("password"))?)
        }
        "start_scan" => ok!(app.start_scan()?),
        "cancel_scan" => ok!(app.cancel_scan()?),
        "get_scan_status" => ok!(app.scan_status()?),
        "get_genres" => ok!(app.genres()?),
        "play_genres" => ok!(app.play_genres(a!("keys"))?),
        "play_album" => ok!(app.play_album(a!("artist"), a!("album"))?),
        "play_track" => ok!(app.play_track(a!("id"))?),
        "toggle_pause" => ok!(app.toggle_pause()?),
        "next" => ok!(app.next()?),
        "previous" => ok!(app.previous()?),
        "seek" => ok!(app.seek(a!("ms"))?),
        "set_volume" => ok!(app.set_volume(a!("v"))?),
        "now_playing" => ok!(app.now_playing()?),
        "get_position" => ok!(app.position()?),
        "get_playlist" => ok!(app.playlist(a!("offset"), a!("limit"), a!("filter"))?),
        "playlist_facets" => ok!(app.playlist_facets()?),
        "playlist_jump" => ok!(app.playlist_jump(a!("index"), a!("id"))?),
        "playlist_add" => ok!(app.playlist_add(a!("ids"), a!("at"))?),
        "playlist_add_genres" => ok!(app.playlist_add_genres(a!("keys"))?),
        "playlist_add_album" => {
            ok!(app.playlist_add_album(a!("artist"), a!("album"), a!("at"))?)
        }
        "playlist_remove" => ok!(app.playlist_remove(a!("index"), a!("id"))?),
        "playlist_move" => ok!(app.playlist_move(a!("from"), a!("to"), a!("id"))?),
        "playlist_asks_replace" => ok!(app.playlist_asks_replace()),
        "playlist_randomize" => ok!(app.playlist_randomize()?),
        "playlist_new" => ok!(app.playlist_new()?),
        "playlist_play_filtered" => ok!(app.playlist_play_filtered(a!("filter"))?),
        "playlist_export_hint" => ok!(app.playlist_export_hint()?),
        // The page saves the text as a file.
        "playlist_export_save" => {
            let path = app
                .data_dir()
                .join(format!("export-{:x}.m3u8", rand::random::<u64>()));
            let done = app.playlist_export(path.clone(), a!("filter"));
            let text = std::fs::read_to_string(&path);
            let _ = std::fs::remove_file(&path);
            Ok(json!({ "count": done?.count, "text": text.map_err(|e| e.to_string())? }))
        }
        "list_album_tracks" => ok!(app.album_tracks(a!("artist"), a!("album"))?),
        "list_artists" => ok!(app.artists()?),
        "list_albums" => ok!(app.albums(a!("artist"))?),
        "search_songs" => ok!(app.search_songs(&arg::<String>(args, "text")?)?),
        "set_lookup_service" => ok!(app.set_lookup_service(a!("service"))?),
        "lookup_services" => ok!(app.lookup_services()),
        // The page opens the address these answer.
        "lookup_track" => ok!(app.lookup_url(
            a!("service"),
            &arg::<String>(args, "artist")?,
            Some(&arg::<String>(args, "title")?)
        )?),
        "lookup_artist" => ok!(app.lookup_url(None, &arg::<String>(args, "artist")?, None)?),
        "lookup_current" => ok!(app.current_lookup_url()?),
        "current_song_text" => ok!(app.current_song_text()?),
        "set_resume_autoplay" => ok!(app.set_resume_autoplay(a!("on"))?),
        "set_crossfade" => ok!(app.set_crossfade(a!("enabled"), a!("secs"))?),
        "set_normalize" => ok!(app.set_normalize(a!("b"))?),
        "ban_current" => ok!(app.ban_current()?),
        "list_banned" => ok!(app.banned()?),
        "unban" => ok!(app.unban(a!("id"))?),
        "set_language" => ok!(app.set_language(a!("lang"))?),
        "merge_genre" => ok!(app.merge_genre(a!("from_key"), a!("into_display"))?),
        "list_merges" => ok!(app.merges()?),
        "unmerge_genre" => ok!(app.unmerge_genre(a!("from_key"))?),
        "known_genres" => ok!(app.known_genres()),
        "list_unreadable" => ok!(app.unreadable()?),
        "unreadable_count" => ok!(app.unreadable_count()?),
        "retry_unreadable" => ok!(app.retry_unreadable(a!("id"))?),
        "reset_settings" => ok!(app.reset_settings(a!("forget_servers"))?),
        "clear_library" => ok!(app.clear_library()?),
        "get_locale" => ok!(i18n::locale(&arg::<String>(args, "lang")?)),
        "list_languages" => ok!(i18n::languages()),
        "app_usage" => ok!(fxmp_app::usage::text()),
        "app_about" => {
            let (version, commit, date) = (
                env!("CARGO_PKG_VERSION"),
                env!("SMP_GIT_HASH"),
                env!("SMP_BUILD_DATE"),
            );
            Ok(json!({
                "name": "fxmp", "version": version, "commit": commit, "build_date": date,
                "url": PROJECT_URL, "text": format!("fxmp {version} ({commit}, {date})"),
            }))
        }
        // What a browser does not have: a sound device to choose, a tray, the mini
        // player, the microphone, a folder picker.
        "list_devices" => ok!(Vec::<String>::new()),
        "get_call_quality"
        | "pick_folder"
        | "set_mini"
        | "set_mic"
        | "mic_respond"
        | "open_local_network_settings" => Ok(Value::Null),
        _ => Err(format!("no command {name}")),
    }
}

/// What a page that (re)connects may have missed: the events that bring it up to date.
pub fn catch_up(app: &App) -> Vec<(&'static str, Value)> {
    let value = |v: Option<Value>| v.unwrap_or_default();
    let state = app.state();
    vec![
        (
            "now-playing",
            value(serde_json::to_value(api::now_playing(state).ok().flatten()).ok()),
        ),
        (
            "connection-status",
            value(serde_json::to_value(app.connection_status().ok().flatten()).ok()),
        ),
        ("libraries-changed", Value::Null),
        ("genres-changed", Value::Null),
        ("playlist-changed", Value::Null),
        ("unreadable-changed", Value::Null),
    ]
}
