//! What the tray menu lists and what its items stand for, for every shell that
//! has a tray icon.

use fxmp_core::catalog::GenreCount;
use fxmp_core::genre::{TAG_PREFIX, UNKNOWN_KEY};

use crate::i18n::{tr, trf};
use crate::state::NowPlaying;

const VOLUME_ID_PREFIX: &str = "vol:";
const OUTPUT_DEFAULT_ID: &str = "out-default";
const OUTPUT_ID_PREFIX: &str = "out:";
/// Genres in the "Genre" submenu besides "All" and the last selection.
pub const TOP_GENRES: usize = 30;
const ALL_GENRES_ID: &str = "genre-all";
const GENRE_ID_PREFIX: &str = "genre:";
/// Longest track label in the menu, in characters.
const LABEL_MAX_CHARS: usize = 60;

/// One item of the "Genre" submenu.
#[derive(Debug, Clone, PartialEq)]
pub struct GenreEntry {
    pub id: String,
    pub label: String,
}

/// A check item of the "Volume" or "Output" submenu.
#[derive(Debug, Clone, PartialEq)]
pub struct CheckEntry {
    pub id: String,
    pub label: String,
    pub checked: bool,
}

/// What a "Genre" submenu item plays.
#[derive(Debug, Clone, PartialEq)]
pub enum GenrePick {
    All,
    One(String),
}

/// "All", then the [`TOP_GENRES`] largest genres by track count, then the genres of
/// `last_selection` that are not among them. "All" and Unknown are in `lang`.
pub fn genre_entries(
    lang: &str,
    genres: &[GenreCount],
    last_selection: &[String],
) -> Vec<GenreEntry> {
    let mut by_count: Vec<&GenreCount> = genres.iter().collect();
    by_count.sort_by(|a, b| {
        b.count
            .cmp(&a.count)
            .then_with(|| a.display.to_lowercase().cmp(&b.display.to_lowercase()))
            .then_with(|| a.key.cmp(&b.key))
    });
    let entry = |g: &GenreCount| GenreEntry {
        id: format!("{GENRE_ID_PREFIX}{}", g.key),
        label: if g.key == UNKNOWN_KEY {
            tr(lang, "genres.unknown")
        } else {
            g.display.clone()
        },
    };
    let mut entries = vec![GenreEntry {
        id: ALL_GENRES_ID.into(),
        label: tr(lang, "genres.all"),
    }];
    // Unsupported genres (tag names) only when selected: the menu keeps to
    // the known ones.
    let (known, tags): (Vec<&GenreCount>, Vec<&GenreCount>) = by_count
        .into_iter()
        .partition(|g| !g.key.starts_with(TAG_PREFIX));
    entries.extend(known.iter().take(TOP_GENRES).map(|g| entry(g)));
    entries.extend(
        known
            .iter()
            .skip(TOP_GENRES)
            .chain(&tags)
            .filter(|g| last_selection.contains(&g.key))
            .map(|g| entry(g)),
    );
    entries
}

/// The volume rounded to the nearest 10 %, 0..=100.
pub fn volume_step(volume: f32) -> u8 {
    if !volume.is_finite() {
        return 0;
    }
    ((volume.clamp(0.0, 1.0) * 10.0).round() * 10.0) as u8
}

/// "0%" … "100%"; the step nearest to `volume` is checked.
pub fn volume_entries(lang: &str, volume: f32) -> Vec<CheckEntry> {
    let current = volume_step(volume);
    (0..=100u8)
        .step_by(10)
        .map(|p| CheckEntry {
            id: format!("{VOLUME_ID_PREFIX}{p}"),
            label: trf(lang, "tray.volume_step", &[("n", &p.to_string())]),
            checked: p == current,
        })
        .collect()
}

/// The volume (0..1) a "Volume" item sets; `None` for other items.
pub fn volume_pick(menu_id: &str) -> Option<f32> {
    let p: u8 = menu_id.strip_prefix(VOLUME_ID_PREFIX)?.parse().ok()?;
    (p <= 100).then(|| f32::from(p) / 100.0)
}

/// "System default", then every output device; a saved device that is not
/// connected stays at the end, marked so. The current one is checked.
pub fn output_entries(lang: &str, devices: &[String], current: Option<&str>) -> Vec<CheckEntry> {
    let mut entries = vec![CheckEntry {
        id: OUTPUT_DEFAULT_ID.into(),
        label: tr(lang, "settings.device_default"),
        checked: current.is_none(),
    }];
    let device = |name: &str, label: String| CheckEntry {
        id: format!("{OUTPUT_ID_PREFIX}{name}"),
        label,
        checked: current == Some(name),
    };
    entries.extend(devices.iter().map(|d| device(d, d.clone())));
    if let Some(saved) = current.filter(|c| !devices.iter().any(|d| d == c)) {
        let label = trf(lang, "settings.device_missing", &[("name", saved)]);
        entries.push(device(saved, label));
    }
    entries
}

/// The device an "Output" item selects (`Some(None)`: system default); `None` for
/// other items.
pub fn output_pick(menu_id: &str) -> Option<Option<String>> {
    if menu_id == OUTPUT_DEFAULT_ID {
        return Some(None);
    }
    menu_id
        .strip_prefix(OUTPUT_ID_PREFIX)
        .map(|name| Some(name.to_string()))
}

/// The genre a menu item id stands for; `None` for other items.
pub fn genre_pick(menu_id: &str) -> Option<GenrePick> {
    if menu_id == ALL_GENRES_ID {
        return Some(GenrePick::All);
    }
    menu_id
        .strip_prefix(GENRE_ID_PREFIX)
        .map(|key| GenrePick::One(key.to_string()))
}

/// "Artist – Title (1991)" for the menu and the tooltip; a long label is shortened
/// before the year.
pub fn track_label(lang: &str, np: Option<&NowPlaying>) -> String {
    let parts: Vec<&str> = np
        .map(|n| [n.artist.trim(), n.title.trim()])
        .into_iter()
        .flatten()
        .filter(|s| !s.is_empty())
        .collect();
    if parts.is_empty() {
        return tr(lang, "tray.nothing_playing");
    }
    let label = parts.join(" – ");
    let year = np
        .and_then(|n| n.year)
        .map(|y| format!(" ({y})"))
        .unwrap_or_default();
    let room = LABEL_MAX_CHARS - year.chars().count();
    if label.chars().count() <= room {
        return label + &year;
    }
    let mut short: String = label.chars().take(room - 1).collect();
    short.push('…');
    short + &year
}

/// Menu item text as shown: macOS menus drop a single `&` (mnemonic marker).
pub fn menu_text(s: &str) -> String {
    s.replace('&', "&&")
}

pub fn pause_label(lang: &str, np: Option<&NowPlaying>) -> String {
    let key = if np.is_some_and(|n| n.paused) {
        "player.resume"
    } else {
        "player.pause"
    };
    tr(lang, key)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn genre(key: &str, count: usize) -> GenreCount {
        GenreCount {
            key: key.into(),
            display: key.to_uppercase(),
            count,
        }
    }

    fn np(artist: &str, title: &str, paused: bool) -> NowPlaying {
        NowPlaying {
            duration_ms: None,
            id: 1,
            artist: artist.into(),
            title: title.into(),
            album: String::new(),
            year: None,
            genre_display: String::new(),
            paused,
        }
    }

    fn with_year(mut n: NowPlaying, year: u16) -> NowPlaying {
        n.year = Some(year);
        n
    }

    #[test]
    fn track_label_ends_with_the_year() {
        assert_eq!(
            track_label("en", Some(&with_year(np("Artist", "Song", false), 1991))),
            "Artist – Song (1991)"
        );
        assert_eq!(
            track_label("en", Some(&with_year(np("", "Song", false), 2003))),
            "Song (2003)"
        );
        // Shortened before the year, which stays.
        let long = "ž".repeat(100);
        let label = track_label("en", Some(&with_year(np("A", &long, false), 1991)));
        assert_eq!(label.chars().count(), LABEL_MAX_CHARS);
        assert!(label.ends_with("… (1991)"), "{label}");
    }

    #[test]
    fn genre_menu_starts_with_all_and_orders_by_count() {
        let genres = [genre("a", 5), genre("b", 50), genre("c", 7)];
        let e = genre_entries("en", &genres, &[]);
        let labels: Vec<_> = e.iter().map(|e| e.label.as_str()).collect();
        assert_eq!(labels, ["All", "B", "C", "A"]);
        assert_eq!(genre_pick(&e[0].id), Some(GenrePick::All));
        assert_eq!(genre_pick(&e[1].id), Some(GenrePick::One("b".into())));
    }

    #[test]
    fn genre_menu_keeps_top_30_plus_last_selection() {
        // g0 has the most tracks, g39 the fewest.
        let genres: Vec<_> = (0..40).map(|i| genre(&format!("g{i}"), 100 - i)).collect();
        let last = ["g35".to_string(), "g2".into(), "gone".into(), "g31".into()];
        let e = genre_entries("en", &genres, &last);
        assert_eq!(e.len(), 1 + TOP_GENRES + 2);
        assert_eq!(e[1].label, "G0");
        assert_eq!(e[TOP_GENRES].label, "G29");
        // Extras that are not in the top 30, by count; unknown keys are left out.
        assert_eq!(e[TOP_GENRES + 1].label, "G31");
        assert_eq!(e[TOP_GENRES + 2].label, "G35");
        let ids: std::collections::HashSet<_> = e.iter().map(|e| &e.id).collect();
        assert_eq!(ids.len(), e.len(), "ids are unique");
    }

    #[test]
    fn genre_menu_ties_sort_by_name_and_empty_catalog_has_only_all() {
        let genres = [genre("zz", 3), genre("aa", 3)];
        let labels: Vec<_> = genre_entries("en", &genres, &[])
            .into_iter()
            .map(|e| e.label)
            .collect();
        assert_eq!(labels, ["All", "AA", "ZZ"]);
        assert_eq!(genre_entries("en", &[], &["x".into()]).len(), 1);
    }

    #[test]
    fn genre_pick_ignores_other_items_and_keeps_odd_keys() {
        assert_eq!(genre_pick("next"), None);
        assert_eq!(
            genre_pick("genre:drum & bass: live"),
            Some(GenrePick::One("drum & bass: live".into()))
        );
    }

    #[test]
    fn track_label_joins_artist_and_title() {
        assert_eq!(
            track_label("en", Some(&np("Artist", "Song", false))),
            "Artist – Song"
        );
        assert_eq!(track_label("en", Some(&np(" ", "Song", false))), "Song");
        assert_eq!(track_label("en", Some(&np("Artist", "", false))), "Artist");
        assert_eq!(track_label("en", None), "Nothing playing");
    }

    #[test]
    fn track_label_is_shortened_for_the_menu() {
        let long = "ž".repeat(100);
        let label = track_label("en", Some(&np("A", &long, false)));
        assert_eq!(label.chars().count(), LABEL_MAX_CHARS);
        assert!(label.ends_with('…'));
    }

    #[test]
    fn menu_text_keeps_ampersands() {
        assert_eq!(menu_text("Drum & Bass"), "Drum && Bass");
        assert_eq!(menu_text("A&&B"), "A&&&&B");
        assert_eq!(menu_text("Plain"), "Plain");
    }

    #[test]
    fn pause_item_says_what_it_does() {
        assert_eq!(pause_label("en", Some(&np("A", "B", false))), "Pause");
        assert_eq!(pause_label("en", Some(&np("A", "B", true))), "Resume");
        assert_eq!(pause_label("en", None), "Pause");
        assert_eq!(pause_label("hr", Some(&np("A", "B", true))), "Nastavi");
        assert_eq!(track_label("hr", None), "Ništa ne svira");
    }

    #[test]
    fn genre_menu_labels_all_and_unknown_in_the_language() {
        let genres = [genre("_none", 5), genre("jazz", 3)];
        let labels = |lang| -> Vec<String> {
            genre_entries(lang, &genres, &[])
                .into_iter()
                .map(|e| e.label)
                .collect()
        };
        assert_eq!(labels("en"), ["All", "Unknown", "JAZZ"]);
        assert_eq!(labels("hr"), ["Sve", "Nepoznato", "JAZZ"]);
    }

    #[test]
    fn volume_menu_checks_the_nearest_ten() {
        let e = volume_entries("en", 0.64);
        assert_eq!(e.len(), 11);
        assert_eq!(e[0].label, "0%");
        assert_eq!(e[10].label, "100%");
        let checked: Vec<_> = e
            .iter()
            .filter(|e| e.checked)
            .map(|e| e.label.as_str())
            .collect();
        assert_eq!(checked, ["60%"]);
        assert_eq!(volume_step(0.65), 70);
        assert_eq!(volume_step(0.04), 0);
        assert_eq!(volume_step(1.0), 100);
        assert_eq!(volume_step(f32::NAN), 0);
        assert_eq!(volume_entries("hr", 0.5)[5].label, "50 %");
    }

    #[test]
    fn volume_items_set_the_volume_they_show() {
        for e in volume_entries("en", 0.3) {
            let v = volume_pick(&e.id).expect(&e.id);
            assert_eq!(volume_step(v).to_string() + "%", e.label);
        }
        assert_eq!(volume_pick("vol:110"), None);
        assert_eq!(volume_pick("next"), None);
    }

    #[test]
    fn output_menu_lists_the_default_and_every_device() {
        let devices = ["MacBook Speakers".to_string(), "Rock & Roll DAC".into()];
        let e = output_entries("en", &devices, None);
        let labels: Vec<_> = e.iter().map(|e| e.label.as_str()).collect();
        assert_eq!(
            labels,
            ["System default", "MacBook Speakers", "Rock & Roll DAC"]
        );
        assert_eq!(e.iter().filter(|e| e.checked).count(), 1);
        assert!(e[0].checked);
        for (entry, want) in e
            .iter()
            .zip([None, Some("MacBook Speakers"), Some("Rock & Roll DAC")])
        {
            assert_eq!(output_pick(&entry.id), Some(want.map(String::from)));
        }
        let e = output_entries("hr", &devices, Some("Rock & Roll DAC"));
        assert_eq!(e[0].label, "Zadani uređaj sustava");
        assert!(e[2].checked && !e[0].checked && !e[1].checked);
        assert_eq!(output_pick("vol:10"), None);
    }

    #[test]
    fn output_menu_keeps_a_saved_device_that_is_not_connected() {
        let devices = ["Speakers".to_string()];
        let e = output_entries("en", &devices, Some("USB DAC"));
        let labels: Vec<_> = e.iter().map(|e| e.label.as_str()).collect();
        assert_eq!(
            labels,
            ["System default", "Speakers", "USB DAC (not connected)"]
        );
        assert!(e[2].checked);
        assert_eq!(output_pick(&e[2].id), Some(Some("USB DAC".into())));
    }
}
