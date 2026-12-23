//! Punctuation and capitals for a finished text: the model
//! `1-800-BAD-CODE/punctuation_fullstop_truecase_english` on ONNX Runtime, and the guard that
//! keeps it from changing words. Ported from Speechless `Engine/punctuation.py` (MIT).

use std::path::Path;
use std::sync::OnceLock;

use ort::environment::Environment;
use ort::session::Session;
use ort::value::Tensor;

use crate::Result;
use crate::tokenizer::{SPACE, Tokenizer};

const MODEL: &str = "english.onnx";
const TOKENIZER: &str = "english.model";
const MAX_CHARACTERS: usize = 4096;
/// What the model was trained on. A longer text is left alone, never cut.
const MAX_TOKENS: usize = 256;
/// Characters of a piece that the model has a capital flag for.
const CAPITALS: usize = 16;
/// The model's marks. The second is for the full stops in an acronym, which are not wanted.
const MARKS: [&str; 5] = ["", "", ".", ",", "?"];

pub struct Punctuator {
    tokenizer: Tokenizer,
    session: Session,
}

/// ONNX Runtime allows one environment per process, also after the first one is dropped, and the
/// model may be loaded again. Only the punctuation thread asks for it.
fn environment() -> ort::Result<&'static Environment> {
    static ENVIRONMENT: OnceLock<Environment> = OnceLock::new();
    match ENVIRONMENT.get() {
        Some(environment) => Ok(environment),
        None => {
            let environment = ort::init().build()?;
            Ok(ENVIRONMENT.get_or_init(|| environment))
        }
    }
}

impl Punctuator {
    /// Whether the model directory has the files, which are optional.
    pub fn is_installed(model_dir: &Path) -> bool {
        [MODEL, TOKENIZER]
            .iter()
            .all(|name| model_dir.join(name).is_file())
    }

    pub fn load(model_dir: &Path) -> Result<Self> {
        let tokenizer = Tokenizer::load(&model_dir.join(TOKENIZER))?;
        let environment = environment()?;
        let path = model_dir.join(MODEL);
        let open = || -> ort::Result<Session> {
            Session::builder(environment)?
                .with_intra_threads(2)?
                .with_inter_threads(1)?
                .with_intra_op_spinning(false)?
                .commit_from_file(&path)
        };
        let session = open().map_err(|error| format!("{}: {error}", path.display()))?;
        Ok(Self { tokenizer, session })
    }

    /// The tokens the model is given for `text`, whose words must be plain.
    pub fn tokens(&self, text: &str) -> Result<Vec<i64>> {
        let tokens = self.encode(text)?;
        Ok(tokens.into_iter().map(|(token, _)| token).collect())
    }

    fn encode(&self, text: &str) -> Result<Vec<(i64, String)>> {
        self.tokenizer
            .encode(&text.replace('’', "'").to_ascii_lowercase())
            .ok_or_else(|| "a character has no token".into())
    }

    /// `text` with capitals and at most one mark after each word, or as it is when it is too long,
    /// has a word that is not plain, or the model would change more than that.
    pub fn format(&mut self, text: &str) -> Result<String> {
        guard(text, || self.propose(text))
    }

    /// The model's version of `text`, or `None` when it has too many tokens.
    fn propose(&mut self, text: &str) -> Result<Option<String>> {
        let tokens = self.encode(text)?;
        if tokens.len() > MAX_TOKENS {
            return Ok(None);
        }
        let ids: Vec<i64> = tokens.iter().map(|(token, _)| *token).collect();
        let input = Tensor::from_array(([1, ids.len()], ids))?;
        let outputs = self.session.run(ort::inputs!["input_ids" => input])?;
        let (_, marks) = outputs["post_preds"].try_extract_tensor::<i64>()?;
        let (_, capitals) = outputs["cap_preds"].try_extract_tensor::<bool>()?;
        let mut proposed = String::new();
        let predictions = marks.iter().zip(capitals.chunks(CAPITALS));
        for ((_, piece), (&mark, capitals)) in tokens.iter().zip(predictions) {
            // The begin and end tokens are no text.
            if piece.is_empty() {
                continue;
            }
            for (i, character) in piece.chars().enumerate() {
                let capital = capitals.get(i) == Some(&true);
                proposed.push(if capital {
                    character.to_ascii_uppercase()
                } else {
                    character
                });
            }
            let mark = usize::try_from(mark).ok().and_then(|mark| MARKS.get(mark));
            proposed.push_str(mark.ok_or("the punctuation model gave an unknown mark")?);
        }
        Ok(Some(proposed.replace(SPACE, " ").trim().to_owned()))
    }
}

/// `text` with the capitals and marks of what `propose` makes of it, and nothing else. It is only
/// asked about a text of plain words that is not too long.
fn guard(text: &str, propose: impl FnOnce() -> Result<Option<String>>) -> Result<String> {
    let suitable = text.chars().count() <= MAX_CHARACTERS && text.split(' ').all(is_plain);
    let proposed = if suitable { propose()? } else { None };
    let merged = proposed.and_then(|proposed| merge(text, &proposed));
    Ok(merged.unwrap_or_else(|| text.to_owned()))
}

/// Letters and digits, with single apostrophes between them.
fn is_plain(word: &str) -> bool {
    word.split(['\'', '’'])
        .all(|part| !part.is_empty() && part.chars().all(|c| c.is_ascii_alphanumeric()))
}

/// `text` with the capitals and marks of `proposed`, or `None` when they differ in more than case
/// and one mark after a word.
fn merge(text: &str, proposed: &str) -> Option<String> {
    let (words, proposed) = (text.split(' '), proposed.split(' '));
    if words.clone().count() != proposed.clone().count() {
        return None;
    }
    let words: Option<Vec<String>> = words
        .zip(proposed)
        .map(|(own, proposed)| {
            let word = proposed.strip_suffix(['.', ',', '?']).unwrap_or(proposed);
            if !word.eq_ignore_ascii_case(&own.replace('’', "'")) {
                return None;
            }
            // Names, identifiers and numbers keep their spelling, and every word its apostrophes.
            let spelled = |c: char| c.is_ascii_uppercase() || c.is_ascii_digit();
            let cased: String = if own.contains(spelled) {
                own.to_owned()
            } else {
                own.chars()
                    .zip(word.chars())
                    .map(|(own, new)| if new.is_ascii_uppercase() { new } else { own })
                    .collect()
            };
            Some(cased + &proposed[word.len()..])
        })
        .collect();
    Some(words?.join(" "))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn formatted(text: &str, proposed: &str) -> String {
        guard(text, || Ok(Some(proposed.to_owned()))).unwrap()
    }

    #[test]
    fn capitals_and_marks_are_taken_over() {
        for (text, proposed, expected) in [
            ("where are you", "Where are you?", "Where are you?"),
            ("yes i can", "Yes, I can.", "Yes, I can."),
            ("you’re late", "You're late.", "You’re late."),
            // Capitals and numbers keep their spelling.
            (
                "ask McCoy or BBC2",
                "Ask mccoy, or bbc2.",
                "Ask McCoy, or BBC2.",
            ),
            ("the b2b deal", "The B2B deal.", "The b2b deal."),
        ] {
            assert_eq!(formatted(text, proposed), expected);
        }
    }

    #[test]
    fn a_text_whose_words_would_change_stays_as_it_is() {
        for (text, proposed) in [
            // Another word.
            ("see you then", "See you than."),
            ("see you then", "See You the."),
            // Another number of words.
            ("a lot of it", "Alot of it."),
            ("cannot", "Can not."),
            ("hello", ""),
            // More than one mark after a word, another one, or one inside.
            ("really", "Really.."),
            ("really", "Really!"),
            ("the us", "The U.S."),
            // The Kelvin sign, whose lowercase is a k.
            ("kelvin", "\u{212a}elvin"),
        ] {
            assert_eq!(formatted(text, proposed), text);
        }
    }

    #[test]
    fn the_model_is_not_asked_about_other_text() {
        let unasked = |text: &str| guard(text, || panic!("asked about {text:?}")).unwrap();
        for text in [
            "",
            " ",
            "two  spaces",
            " hello",
            "hello ",
            "one\ntwo",
            "a.b",
            "well-known",
            "'tis",
            "dogs'",
            "it''s",
            "café",
            "٣",
            "wait... what",
        ] {
            assert_eq!(unasked(text), text);
        }
        let long = "a".repeat(MAX_CHARACTERS + 1);
        assert_eq!(unasked(&long), long);
        for text in ["it's 3 o'clock", "rock’n’roll", &long[1..]] {
            let proposed = text.replace('’', "'") + ".";
            assert_eq!(formatted(text, &proposed), format!("{text}."));
        }
    }

    #[test]
    fn without_a_proposal_or_with_an_error() {
        // Too many tokens.
        assert_eq!(guard("hello", || Ok(None)).unwrap(), "hello");
        // The caller falls back to its text.
        assert!(guard("hello", || Err("no".into())).is_err());
    }
}
