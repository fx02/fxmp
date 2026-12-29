//! The text of the "new track" notification.

use crate::state::NowPlaying;

/// Notification title and body: "Artist – Title", and the year (or nothing). The
/// notification carries no image; macOS still shows the app icon.
pub fn notification_text(np: &NowPlaying) -> (String, String) {
    let title = [np.artist.trim(), np.title.trim()]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" – ");
    (title, np.year.map(|y| y.to_string()).unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn np(artist: &str, title: &str, year: Option<u16>) -> NowPlaying {
        NowPlaying {
            duration_ms: None,
            id: 1,
            artist: artist.into(),
            title: title.into(),
            album: "Album".into(),
            year,
            genre_display: String::new(),
            paused: false,
        }
    }

    #[test]
    fn notification_is_artist_and_title_with_the_year_as_body() {
        let (title, body) = notification_text(&np("Artist", "Song", Some(1991)));
        assert_eq!(title, "Artist – Song");
        assert_eq!(body, "1991");
    }

    #[test]
    fn notification_leaves_out_missing_parts() {
        assert_eq!(
            notification_text(&np("Artist", "Song", None)),
            ("Artist – Song".to_string(), String::new())
        );
        assert_eq!(notification_text(&np(" ", "Song", None)).0, "Song");
    }
}
