//! Finding songs by words, whatever their case and accents.

/// `text` for comparing: lower case, without accents ("Đorđe Balašević" ->
/// "dorde balasevic"), like `foldForSearch` of the user interfaces.
pub fn fold(text: &str) -> String {
    if text.is_ascii() {
        return text.trim().to_ascii_lowercase();
    }
    icu_normalizer::DecomposingNormalizerBorrowed::new_nfd()
        .normalize(text)
        .chars()
        .filter(|c| !('\u{300}'..='\u{36f}').contains(c))
        .map(|c| if matches!(c, 'đ' | 'Đ') { 'd' } else { c })
        .flat_map(char::to_lowercase)
        .collect::<String>()
        .trim()
        .to_string()
}

/// Whether a song matches folded `words`: each is in the title or the artist, and
/// at least one in the title (the artists have a list of their own).
pub fn song_matches(words: &[&str], artist: &str, title: &str) -> bool {
    words.iter().any(|w| title.contains(w))
        && words
            .iter()
            .all(|w| title.contains(w) || artist.contains(w))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accents_and_case_do_not_matter() {
        assert_eq!(fold(" Đorđe Balašević "), "dorde balasevic");
        assert_eq!(fold("ŠTO TE NEMA"), "sto te nema");
        assert_eq!(fold("Beyonce\u{301}"), "beyonce");
        assert_eq!(fold("Кино"), "кино");
    }

    #[test]
    fn words_are_in_the_title_or_the_artist_but_one_in_the_title() {
        let hit = |words: &[&str]| song_matches(words, "queen", "radio ga ga");
        assert!(hit(&["radio"]));
        assert!(hit(&["queen", "ga"]));
        assert!(!hit(&["queen"]), "that is the artist");
        assert!(!hit(&["queen", "bohemian"]));
        assert!(!hit(&[]));
    }
}
