//! This device's look (`look.json` in the data folder, as the macOS app keeps it).

use std::path::Path;

use fxmp_app::weblook::LOOK_FILE;
use serde_json::{Map, Value};

/// In the order of the lists in Settings and of the `Look` global.
pub const SLIDERS: [&str; 5] = ["classic", "thin", "thick", "split", "pill"];
pub const SKINS: [&str; 4] = ["classic", "light", "night", "tonal"];

fn read(folder: &Path) -> Map<String, Value> {
    std::fs::read(folder.join(LOOK_FILE))
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

/// The place in `names` of the choice stored under `key`; anything unknown is the first.
pub fn load(folder: &Path, key: &str, names: &[&str]) -> usize {
    let look = read(folder);
    let stored = look.get(key).and_then(Value::as_str);
    names.iter().position(|n| Some(*n) == stored).unwrap_or(0)
}

/// Keeps the other keys of the file.
pub fn save(folder: &Path, key: &str, name: &str) -> std::io::Result<()> {
    let mut look = read(folder);
    look.insert(key.into(), name.into());
    std::fs::write(folder.join(LOOK_FILE), Value::Object(look).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_choice_is_kept_beside_the_others() {
        let dir = std::env::temp_dir().join(format!("fxmp-look-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(load(&dir, "skin", &SKINS), 0);
        save(&dir, "skin", "night").unwrap();
        save(&dir, "sliders", "pill").unwrap();
        assert_eq!(load(&dir, "skin", &SKINS), 2);
        assert_eq!(load(&dir, "sliders", &SLIDERS), 4);
        save(&dir, "skin", "gone").unwrap();
        assert_eq!(load(&dir, "skin", &SKINS), 0);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
