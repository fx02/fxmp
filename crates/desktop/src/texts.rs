//! The wording rules of the web UI (ui/lib.mjs) and the Mac app
//! (apple/macos/Sources/Logic) for this window.

use fxmp_app::api::{Album, AlbumTrack, Genre};
use fxmp_app::connection::{ConnStatus, FailedServer, LibraryStatus, StatusPayload};
use fxmp_app::i18n::{self, t, tf};
use fxmp_app::settings::LibrarySource;
use fxmp_core::search::fold;
use fxmp_core::{LibraryId, DEFAULT_LIBRARY};
use serde::Deserialize;

/// A text that depends on the number `{n}`: its form for `n` in the app's language.
pub fn tn(key: &str, n: usize, params: &[(&str, &str)]) -> String {
    let lang = i18n::current();
    let form = plural_form(&lang, n);
    let forms = i18n::locale(&lang).get(key);
    let text = forms.and_then(|f| f.get(form).or_else(|| f.get("other"))?.as_str());
    let mut text = text.unwrap_or(key).replace("{n}", &n.to_string());
    for (name, value) in params {
        text = text.replace(&format!("{{{name}}}"), value);
    }
    text
}

/// The plural forms of Unicode's CLDR for the app's languages.
fn plural_form(lang: &str, n: usize) -> &'static str {
    match (lang, n % 10, n % 100) {
        ("hr", 1, tens) if tens != 11 => "one",
        ("hr", 2..=4, tens) if !(12..=14).contains(&tens) => "few",
        ("hr", ..) => "other",
        _ if n == 1 => "one",
        _ => "other",
    }
}

/// The genre key of tracks without a usable genre name.
const UNKNOWN_GENRE: &str = "_none";
/// Key prefix of a genre that tags name but that is not a known genre.
const TAG_GENRE: &str = "_tag:";

/// "Artist – Title (1991)"; "—" when nothing plays.
pub fn track_label(artist: &str, title: &str, year: Option<u16>) -> String {
    let label = [artist.trim(), title.trim()]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" – ");
    match year.filter(|y| *y != 0) {
        _ if label.is_empty() => "—".into(),
        Some(year) => format!("{label} ({year})"),
        None => label,
    }
}

/// `ms` as "m:ss", or "h:mm:ss" from an hour on (or always, with `hours`).
pub fn format_time(ms: u64, hours: bool) -> String {
    let total = ms / 1000;
    let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60);
    if hours || h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m}:{s:02}")
    }
}

/// "1:23 / 4:56"; just the elapsed time when the length is unknown.
pub fn position_text(position: u64, duration: Option<u64>) -> String {
    match duration.filter(|d| *d > 0) {
        None => format_time(position, false),
        Some(d) => {
            let hours = d >= 3_600_000;
            let at = format_time(position.min(d), hours);
            format!("{at} / {}", format_time(d, hours))
        }
    }
}

pub fn status_key(status: ConnStatus) -> &'static str {
    match status {
        ConnStatus::Ok => "ok",
        ConnStatus::Secondary => "secondary",
        ConnStatus::Unreachable => "unreachable",
        ConnStatus::Auth => "auth",
        ConnStatus::NotFound => "notfound",
        ConnStatus::Timeout => "timeout",
        ConnStatus::NoRoute => "noroute",
        ConnStatus::Missing => "missing",
    }
}

pub fn conn_message(status: ConnStatus) -> String {
    t(&format!("conn.{}", status_key(status)))
}

/// Whether the music cannot be read: shown as a problem, with Retry.
pub fn is_problem(status: ConnStatus) -> bool {
    !matches!(status, ConnStatus::Ok | ConnStatus::Secondary)
}

/// "smb://host/share/folder" of a failed server (no user, no password).
fn server_address(f: &FailedServer) -> String {
    let parts: Vec<&str> = [&f.host, &f.share, &f.root]
        .into_iter()
        .map(|s| s.trim_matches(['/', '\\']))
        .filter(|s| !s.is_empty())
        .collect();
    format!("smb://{}", parts.join("/"))
}

/// What is wrong with one library, in words that say what to fix.
pub fn conn_problem(lib: &LibraryStatus) -> String {
    let Some(f) = &lib.failed else {
        return match lib.status {
            ConnStatus::Unreachable if !lib.name.trim().is_empty() => {
                tf("conn.unreachable_to", &[("where", lib.name.trim())])
            }
            status => conn_message(status),
        };
    };
    let address = server_address(f);
    let host = f.host.as_str();
    match lib.status {
        ConnStatus::Auth => tf("conn.auth_to", &[("user", &f.username), ("host", host)]),
        ConnStatus::NotFound => tf("conn.notfound_to", &[("where", &address)]),
        ConnStatus::Timeout => tf("conn.timeout_to", &[("host", host)]),
        ConnStatus::NoRoute => tf("conn.noroute_to", &[("host", host)]),
        ConnStatus::Unreachable => tf("conn.unreachable_to", &[("where", &address)]),
        ConnStatus::Secondary => tf("conn.secondary_from", &[("host", host)]),
        status => conn_message(status),
    }
}

/// The problems of the libraries in the worst state, each once.
pub fn conn_problems(payload: &StatusPayload) -> Vec<String> {
    let mut texts: Vec<String> = Vec::new();
    for lib in payload
        .libraries
        .iter()
        .filter(|l| l.status == payload.status)
    {
        let text = conn_problem(lib);
        if !texts.contains(&text) {
            texts.push(text);
        }
    }
    if texts.is_empty() {
        texts.push(conn_message(payload.status));
    }
    texts
}

/// The status line.
pub fn conn_status_text(payload: &StatusPayload) -> String {
    if is_problem(payload.status) {
        conn_problems(payload).join("; ")
    } else {
        conn_message(payload.status)
    }
}

/// "Name (1999)", the year left out when unknown.
pub fn album_label(album: &Album) -> String {
    let name = if album.name.is_empty() {
        t("albums.unknown")
    } else {
        album.name.clone()
    };
    match album.year.filter(|y| *y != 0) {
        Some(y) => tf("albums.year", &[("name", &name), ("year", &y.to_string())]),
        None => name,
    }
}

/// "3. Title (1999)", the artist only when it is not the album's artist.
pub fn album_track_label(track: &AlbumTrack, artist: &str) -> String {
    let shown = if track.artist == artist {
        ""
    } else {
        &track.artist
    };
    let label = track_label(shown, &track.title, track.year);
    match track.track_no.filter(|n| *n > 0) {
        Some(n) => format!("{n}. {label}"),
        None => label,
    }
}

/// A row of the genre list: a genre with its name as shown, or a heading.
#[derive(Debug, PartialEq)]
pub enum GenreRow {
    Genre {
        key: String,
        name: String,
        count: usize,
    },
    Heading(String),
}

/// The genres that match `query`: the known ones, then under "Unsupported
/// genres" the names from the tags and Unknown; the heading only between both.
pub fn genre_rows(genres: &[Genre], query: &str) -> Vec<GenreRow> {
    let query = fold(query);
    let (mut known, mut tags, mut unknown) = (Vec::new(), Vec::new(), Vec::new());
    for g in genres {
        let name = if g.key == UNKNOWN_GENRE {
            t("genres.unknown")
        } else {
            g.display.clone()
        };
        if !fold(&name).contains(&query) {
            continue;
        }
        let part = if g.key == UNKNOWN_GENRE {
            &mut unknown
        } else if g.key.starts_with(TAG_GENRE) {
            &mut tags
        } else {
            &mut known
        };
        part.push(GenreRow::Genre {
            key: g.key.clone(),
            name,
            count: g.count,
        });
    }
    tags.append(&mut unknown);
    if !known.is_empty() && !tags.is_empty() {
        known.push(GenreRow::Heading(t("genres.unsupported")));
    }
    known.append(&mut tags);
    known
}

/// Genres that `from` can be merged into: the known genres that have tracks,
/// then, only while searching, the other known genres; each part sorted.
pub fn merge_choices(known: &[String], genres: &[Genre], from: &str, query: &str) -> Vec<String> {
    let query = fold(query);
    let sorted = |mut names: Vec<String>| {
        names.retain(|n| fold(n).contains(&query));
        names.sort_by_key(|n| fold(n));
        names
    };
    let present: Vec<&Genre> = genres
        .iter()
        .filter(|g| g.key != UNKNOWN_GENRE && !g.key.starts_with(TAG_GENRE))
        .collect();
    let mut names = sorted(
        present
            .iter()
            .filter(|g| g.key != from)
            .map(|g| g.display.clone())
            .collect(),
    );
    if !query.is_empty() {
        let other = known
            .iter()
            .filter(|n| !present.iter().any(|g| g.display == **n));
        names.extend(sorted(other.cloned().collect()));
    }
    names
}

/// The name of a library: its own, else what it is.
pub fn library_name(id: LibraryId, name: &str, source: Option<&LibrarySource>) -> String {
    if !name.trim().is_empty() {
        return name.trim().into();
    }
    if id == DEFAULT_LIBRARY {
        return t("libraries.main");
    }
    let from_source = match source {
        Some(LibrarySource::Local { path }) => path
            .split(['/', '\\'])
            .rfind(|p| !p.is_empty())
            .unwrap_or_default(),
        Some(LibrarySource::Smb { primary, .. }) => primary.host.trim(),
        None => "",
    };
    match from_source {
        "" => tf("libraries.number", &[("id", &id.to_string())]),
        name => name.into(),
    }
}

/// The payload of `scan-progress`.
#[derive(Deserialize)]
pub struct ScanProgress {
    seen: usize,
    failed: usize,
    library: Option<LibraryRef>,
    library_index: usize,
    library_count: usize,
}

#[derive(Deserialize)]
struct LibraryRef {
    id: LibraryId,
    name: String,
}

/// The payload of `scan-done`.
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct ScanDone {
    total: usize,
    read: usize,
    failed: usize,
    removed: usize,
    cancelled: bool,
    cancel_reason: Option<String>,
    error: Option<String>,
    skipped_dirs: usize,
    offline: Vec<LibraryRef>,
    from_backup: Vec<LibraryRef>,
    looks_empty: Vec<LibraryRef>,
}

pub fn scan_progress_text(p: Option<&ScanProgress>) -> String {
    let Some(p) = p else {
        return t("scan.listing");
    };
    let mut text = t("scan.listing");
    if p.seen > 0 {
        text = tf(
            "scan.progress",
            &[("files", &tn("scan.files", p.seen, &[]))],
        );
        if p.failed > 0 {
            let n = p.failed.to_string();
            text = tf("scan.unreadable", &[("text", &text), ("n", &n)]);
        }
    }
    match &p.library {
        Some(lib) if p.library_count > 1 => tf(
            "scan.library_progress",
            &[
                ("library", &library_name(lib.id, &lib.name, None)),
                ("index", &p.library_index.to_string()),
                ("count", &p.library_count.to_string()),
                ("text", &text),
            ],
        ),
        _ => text,
    }
}

pub fn scan_done_text(d: &ScanDone) -> String {
    if d.cancelled {
        return d
            .cancel_reason
            .clone()
            .unwrap_or_else(|| t("scan.cancelled"));
    }
    if let Some(error) = &d.error {
        return tf("scan.failed", &[("error", error)]);
    }
    let mut parts = vec![tf(
        "scan.done",
        &[
            ("files", &tn("scan.files", d.total, &[])),
            ("read", &d.read.to_string()),
            ("failed", &d.failed.to_string()),
            ("removed", &d.removed.to_string()),
        ],
    )];
    if d.skipped_dirs > 0 {
        parts.push(tn("scan.skipped_dirs", d.skipped_dirs, &[]));
    }
    for (key, libraries) in [
        ("scan.offline", &d.offline),
        ("scan.from_backup", &d.from_backup),
        ("scan.looks_empty", &d.looks_empty),
    ] {
        if !libraries.is_empty() {
            let names: Vec<String> = libraries
                .iter()
                .map(|l| library_name(l.id, &l.name, None))
                .collect();
            parts.push(tf(key, &[("names", &names.join(", "))]));
        }
    }
    parts.join(" ")
}

/// Why a file is unreadable, in words; "Unknown reason" when not recorded.
pub fn reason_text(code: Option<&str>) -> String {
    let key = format!("unreadable.reason_{}", code.unwrap_or("unknown"));
    match t(&key) {
        text if text == key => t("unreadable.reason_unknown"),
        text => text,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plurals_follow_the_language() {
        let forms = |ns: &[usize]| ns.iter().map(|n| plural_form("hr", *n)).collect::<Vec<_>>();
        assert_eq!(forms(&[1, 21, 101]), ["one"; 3]);
        assert_eq!(forms(&[2, 34, 104]), ["few"; 3]);
        assert_eq!(forms(&[0, 5, 11, 12, 14, 111]), ["other"; 6]);
        assert_eq!(
            (plural_form("en", 1), plural_form("en", 21)),
            ("one", "other")
        );
        assert_eq!(
            tn("playlist.count_filtered", 9, &[("shown", "3")]),
            "3 of 9 tracks"
        );
    }

    #[test]
    fn scan_results_name_the_libraries_left_alone() {
        let done: ScanDone = serde_json::from_value(serde_json::json!({
            "total": 1, "read": 1, "offline": [{"id": 3, "name": ""}],
        }))
        .unwrap();
        let text = scan_done_text(&done);
        assert!(
            text.contains("1 file.") && text.contains("Library 3"),
            "{text}"
        );
        assert_eq!(reason_text(Some("no-such")), "Unknown reason");
    }

    fn genre(key: &str, display: &str) -> Genre {
        Genre {
            key: key.into(),
            display: display.into(),
            count: 1,
        }
    }

    #[test]
    fn labels_and_times() {
        assert_eq!(
            track_label("Queen", " Radio ", Some(1984)),
            "Queen – Radio (1984)"
        );
        assert_eq!(track_label("", "Radio", Some(0)), "Radio");
        assert_eq!(track_label(" ", "", Some(1984)), "—");
        assert_eq!(position_text(83_000, Some(296_000)), "1:23 / 4:56");
        assert_eq!(position_text(83_000, Some(3_600_000)), "0:01:23 / 1:00:00");
        assert_eq!(position_text(9_000, None), "0:09");
    }

    #[test]
    fn genres_are_grouped_and_searched_without_accents() {
        let all = [
            genre("_none", ""),
            genre("_tag:x", "Xyz"),
            genre("rock", "Röck"),
        ];
        let names: Vec<String> = genre_rows(&all, "")
            .into_iter()
            .map(|r| match r {
                GenreRow::Genre { name, .. } => name,
                GenreRow::Heading(h) => format!("# {h}"),
            })
            .collect();
        assert_eq!(names, ["Röck", "# Unsupported genres", "Xyz", "Unknown"]);
        // One part alone has no heading.
        assert_eq!(genre_rows(&all, "rock").len(), 1);
    }

    #[test]
    fn merge_offers_other_known_genres_only_while_searching() {
        let all = [
            genre("rock", "Rock"),
            genre("pop", "Pop"),
            genre("_tag:x", "Xyz"),
        ];
        let known = ["Rock".to_string(), "Pop".into(), "Post-Rock".into()];
        assert_eq!(merge_choices(&known, &all, "pop", ""), ["Rock"]);
        assert_eq!(
            merge_choices(&known, &all, "pop", "ROCK"),
            ["Rock", "Post-Rock"]
        );
    }

    #[test]
    fn a_problem_names_the_server() {
        let lib = |status| LibraryStatus {
            id: 1,
            name: String::new(),
            status,
            failed: Some(FailedServer {
                which: "primary",
                host: "nas".into(),
                share: "/Music/".into(),
                root: String::new(),
                username: "me".into(),
            }),
        };
        let payload = StatusPayload {
            status: ConnStatus::Auth,
            libraries: vec![
                lib(ConnStatus::Auth),
                lib(ConnStatus::Auth),
                lib(ConnStatus::Ok),
            ],
        };
        assert_eq!(
            conn_status_text(&payload),
            "nas refused the password for me"
        );
        assert!(conn_problem(&lib(ConnStatus::NotFound)).ends_with("smb://nas/Music"));
    }
}
