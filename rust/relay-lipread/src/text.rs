//! The words of a sentence: what the lip-reading model would write for it, its tokens, and how
//! many words another text gets wrong.

use std::sync::OnceLock;

use crate::tokenizer::Tokenizer;

/// Lowercase words of letters, digits and apostrophes with one space between them, as the model
/// writes.
pub fn plain(text: &str) -> String {
    let text = text.replace('\u{2019}', "'").to_lowercase();
    let kept = |c: char| c.is_ascii_alphanumeric() || c == '\'';
    let words = text.split(|c| !kept(c)).filter(|word| !word.is_empty());
    words.collect::<Vec<_>>().join(" ")
}

/// The model's tokens for a plain text, or `None` when it has no word or a character the model
/// does not know.
pub fn tokens(plain: &str) -> Option<Vec<u32>> {
    static TOKENIZER: OnceLock<Tokenizer> = OnceLock::new();
    if plain.is_empty() {
        return None;
    }
    let pieces = TOKENIZER.get_or_init(Tokenizer::of_lips).split(plain)?;
    Some(pieces.iter().map(|(token, _)| *token as u32).collect())
}

/// The fewest words to insert, delete or replace to turn one plain text into the other.
pub fn word_errors(spoken: &str, read: &str) -> usize {
    let read: Vec<&str> = read.split_whitespace().collect();
    let mut row: Vec<usize> = (0..=read.len()).collect();
    for (i, word) in spoken.split_whitespace().enumerate() {
        let mut diagonal = std::mem::replace(&mut row[0], i + 1);
        for (j, other) in read.iter().enumerate() {
            let replaced = diagonal + usize::from(word != *other);
            diagonal = row[j + 1];
            row[j + 1] = replaced.min(diagonal + 1).min(row[j] + 1);
        }
    }
    row[read.len()]
}

pub fn word_count(plain: &str) -> usize {
    plain.split_whitespace().count()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sentence_is_reduced_to_what_the_model_writes() {
        assert_eq!(
            plain(" Don\u{2019}t stop, re-run it! "),
            "don't stop re run it"
        );
        assert_eq!(plain("... ?"), "");
    }

    #[test]
    fn tokens_are_the_models_own() {
        // From sentencepiece 0.2.0 with FLARE's spm_unigram1000.model, and dict.wrd.txt.
        let known = |text: &str| tokens(text).unwrap();
        assert_eq!(
            known("people like me so being able"),
            [68, 81, 57, 32, 267, 405]
        );
        assert_eq!(tokens(""), None);
        assert_eq!(tokens("日"), None);
    }

    #[test]
    fn word_errors_are_counted_as_edits() {
        for (spoken, read, errors) in [
            ("open the file", "open the file", 0),
            ("open the file", "open a file", 1),
            ("open the file", "the file", 1),
            ("open the file", "please open the file now", 2),
            ("open the file", "", 3),
            ("", "open", 1),
        ] {
            assert_eq!(word_errors(spoken, read), errors, "{read}");
        }
    }
}
