//! The look (slider style, player skin) the Tauri app kept in its web view's
//! localStorage under `fxmp.look`, brought over once to a native app's
//! `look.json`. WebKit keeps localStorage in SQLite: one database per origin,
//! values as UTF-16LE text. Anything unreadable is simply not brought over.

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags, OptionalExtension};

/// The localStorage key the web UI keeps the look under (`ui/app.js`).
pub const KEY: &str = "fxmp.look";
/// The native app's file for the look, in its data folder.
pub const LOOK_FILE: &str = "look.json";
/// The Tauri app's page origin, as WebKit names it.
const ORIGIN_SCHEME: &str = "tauri";
const ORIGIN_HOST: &str = "localhost";

/// The localStorage databases of the Tauri app's page under `webkit_dir`
/// (`~/Library/WebKit/<bundle id>`): the current layout
/// (`WebsiteData/Default/<salted origin>/<salted origin>/LocalStorage/localstorage.sqlite3`,
/// with the origin spelled out in an `origin` file beside `LocalStorage`) and
/// the older one (`WebsiteData/LocalStorage/tauri_localhost_0.localstorage`).
pub fn databases(webkit_dir: &Path) -> Vec<PathBuf> {
    let data = webkit_dir.join("WebsiteData");
    let mut found = Vec::new();
    for top in read_dirs(&data.join("Default")) {
        for origin_dir in read_dirs(&top) {
            let db = origin_dir.join("LocalStorage").join("localstorage.sqlite3");
            if db.is_file() && is_tauri_origin(&origin_dir.join("origin")) {
                found.push(db);
            }
        }
    }
    let old = data
        .join("LocalStorage")
        .join(format!("{ORIGIN_SCHEME}_{ORIGIN_HOST}_0.localstorage"));
    if old.is_file() {
        found.push(old);
    }
    found
}

fn read_dirs(dir: &Path) -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = std::fs::read_dir(dir)
        .map(|entries| {
            entries
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.is_dir())
                .collect()
        })
        .unwrap_or_default();
    dirs.sort();
    dirs
}

/// WebKit's `origin` file holds the scheme and the host as length-prefixed
/// strings (twice: the top origin and the frame's); both must be the Tauri page's.
fn is_tauri_origin(file: &Path) -> bool {
    let Ok(bytes) = std::fs::read(file) else {
        return false;
    };
    let contains = |needle: &str| bytes.windows(needle.len()).any(|w| w == needle.as_bytes());
    contains(ORIGIN_SCHEME) && contains(ORIGIN_HOST)
}

/// The look saved in one localStorage database, as a JSON object; read from a
/// copy (with its journal files), so the Tauri app's own files are never
/// opened, even read-only.
pub fn read_look(db: &Path, scratch: &Path) -> Option<serde_json::Map<String, serde_json::Value>> {
    std::fs::create_dir_all(scratch).ok()?;
    let copy = scratch.join("localstorage.sqlite3");
    std::fs::copy(db, &copy).ok()?;
    for suffix in ["-wal", "-shm"] {
        let journal = PathBuf::from(format!("{}{suffix}", db.display()));
        if journal.is_file() {
            std::fs::copy(
                &journal,
                scratch.join(format!("localstorage.sqlite3{suffix}")),
            )
            .ok()?;
        }
    }
    let connection = Connection::open_with_flags(
        &copy,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok()?;
    let value: Option<Vec<u8>> = connection
        .query_row("SELECT value FROM ItemTable WHERE key = ?1", [KEY], |row| {
            row.get(0)
        })
        .optional()
        .ok()?;
    parse_value(&value?)
}

/// A localStorage value (UTF-16LE text) as a JSON object.
pub fn parse_value(bytes: &[u8]) -> Option<serde_json::Map<String, serde_json::Value>> {
    let (pairs, rest) = bytes.as_chunks::<2>();
    if !rest.is_empty() {
        return None;
    }
    let units: Vec<u16> = pairs.iter().map(|pair| u16::from_le_bytes(*pair)).collect();
    let text = String::from_utf16(&units).ok()?;
    match serde_json::from_str(&text).ok()? {
        serde_json::Value::Object(map) => Some(map),
        _ => None,
    }
}

/// Writes `data_dir/look.json` from the Tauri app's localStorage under
/// `webkit_dir`, unless the file exists already (the native app's own choice
/// wins, and this runs at every start). Returns whether a look was brought over.
pub fn import(webkit_dir: &Path, data_dir: &Path) -> bool {
    let target = data_dir.join(LOOK_FILE);
    if target.exists() {
        return false;
    }
    let scratch = data_dir.join(".look-import");
    let mut imported = false;
    for db in databases(webkit_dir) {
        let _ = std::fs::remove_dir_all(&scratch);
        let Some(look) = read_look(&db, &scratch) else {
            continue;
        };
        let text = serde_json::Value::Object(look).to_string();
        match std::fs::write(&target, text) {
            Ok(()) => {
                log::info!("look brought over from the web view: {}", db.display());
                imported = true;
            }
            Err(e) => log::warn!("cannot write {}: {e}", target.display()),
        }
        break;
    }
    let _ = std::fs::remove_dir_all(&scratch);
    imported
}

#[cfg(test)]
mod tests {
    use super::*;

    fn utf16(text: &str) -> Vec<u8> {
        text.encode_utf16().flat_map(|u| u.to_le_bytes()).collect()
    }

    /// A WebKit folder in the current layout with `value` under `fxmp.look`.
    fn webkit_with(root: &Path, key: &str, value: &[u8], origin: &[u8]) -> PathBuf {
        let webkit = root.join("WebKit");
        let origin_dir = webkit.join("WebsiteData/Default/SALT/SALT");
        std::fs::create_dir_all(origin_dir.join("LocalStorage")).unwrap();
        std::fs::write(origin_dir.join("origin"), origin).unwrap();
        let db = Connection::open(origin_dir.join("LocalStorage/localstorage.sqlite3")).unwrap();
        db.execute_batch(
            "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, \
             value BLOB NOT NULL ON CONFLICT FAIL);",
        )
        .unwrap();
        db.execute(
            "INSERT INTO ItemTable (key, value) VALUES (?1, ?2)",
            rusqlite::params![key, value],
        )
        .unwrap();
        webkit
    }

    const TAURI_ORIGIN: &[u8] = b"\x05\0\0\0\x01tauri\x09\0\0\0\x01localhost\0";

    #[test]
    fn values_are_utf16_json_objects() {
        let look = parse_value(&utf16(r#"{"sliders":"split","skin":"classic"}"#)).unwrap();
        assert_eq!(look["sliders"], "split");
        assert_eq!(look["skin"], "classic");
        assert!(parse_value(&utf16("[1]")).is_none(), "not an object");
        assert!(parse_value(&utf16("{broken")).is_none());
        assert!(parse_value(b"\x7b").is_none(), "odd length");
    }

    #[test]
    fn the_look_is_brought_over_once_and_never_over_the_native_choice() {
        let root = tempfile::tempdir().unwrap();
        let webkit = webkit_with(
            root.path(),
            KEY,
            &utf16(r#"{"sliders":"thick","skin":"night"}"#),
            TAURI_ORIGIN,
        );
        let data = root.path().join("data");
        std::fs::create_dir_all(&data).unwrap();
        assert!(import(&webkit, &data));
        let saved: serde_json::Value =
            serde_json::from_slice(&std::fs::read(data.join(LOOK_FILE)).unwrap()).unwrap();
        assert_eq!(saved["sliders"], "thick");
        assert_eq!(saved["skin"], "night");
        assert!(!data.join(".look-import").exists(), "the copy is removed");

        std::fs::write(data.join(LOOK_FILE), r#"{"sliders":"pill"}"#).unwrap();
        assert!(!import(&webkit, &data), "an existing look.json wins");
        assert_eq!(
            std::fs::read_to_string(data.join(LOOK_FILE)).unwrap(),
            r#"{"sliders":"pill"}"#
        );
    }

    #[test]
    fn nothing_usable_brings_nothing_over() {
        let root = tempfile::tempdir().unwrap();
        let data = root.path().join("data");
        std::fs::create_dir_all(&data).unwrap();
        // No WebKit folder at all.
        assert!(!import(&root.path().join("missing"), &data));
        // Another origin's storage.
        let other = webkit_with(
            &root.path().join("a"),
            KEY,
            &utf16(r#"{"sliders":"thin"}"#),
            b"\x05\0\0\0\x01https\x07\0\0\0\x01example\0",
        );
        assert!(!import(&other, &data));
        // Another key, and a value that is not JSON.
        let no_key = webkit_with(&root.path().join("b"), "other", &utf16("{}"), TAURI_ORIGIN);
        assert!(!import(&no_key, &data));
        let broken = webkit_with(&root.path().join("c"), KEY, &utf16("{"), TAURI_ORIGIN);
        assert!(!import(&broken, &data));
        assert!(!data.join(LOOK_FILE).exists());
    }
}
