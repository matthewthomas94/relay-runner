//! The sentencepiece tokenizer of the punctuation model: the unigram search over the pieces in
//! `english.model`, which has no normaliser, so that text only gets its spaces marked.
//!
//! The crates sentencepiece-rs 0.2.2 and sentencepiece-rust 0.1.1 split 2% of 100,000 made-up
//! texts differently from the reference. They add scores in FP32; sentencepiece adds in FP64 and
//! keeps FP32, which decides between splits that are equally good. This one agrees on all.

use std::collections::HashMap;
use std::path::Path;

use crate::Result;
use crate::search::UNK;

/// The tokens `<s>` and `</s>`.
const BEGIN: i64 = 1;
const END: i64 = 2;
/// Stands for a space, and starts every text.
pub const SPACE: &str = "\u{2581}";
/// The type of a piece that is text, unlike `<s>` or `<unk>`.
const NORMAL: u64 = 1;

pub struct Tokenizer {
    /// The token and the score of every piece.
    pieces: HashMap<String, (i64, f32)>,
    /// The length of the longest piece in bytes.
    longest: usize,
}

/// The last piece of the best split of a text's beginning.
#[derive(Clone, Copy)]
struct Step {
    /// Of the whole split.
    score: f32,
    start: usize,
    token: i64,
}

impl Tokenizer {
    pub fn load(path: &Path) -> Result<Self> {
        let failed = |error: &str| format!("{}: {error}", path.display());
        let model = std::fs::read(path).map_err(|error| failed(&error.to_string()))?;
        Ok(Self::parse(&model).ok_or_else(|| failed("not a sentencepiece model"))?)
    }

    /// The tokenizer of the lip-reading model: the pieces of `dict.wrd.txt` in the same order, with
    /// their scores from FLARE's `spm_unigram1000.vocab` (MIT), which the model directory lacks.
    pub fn of_lips() -> Self {
        let lines = include_str!("pieces.tsv").lines();
        let pieces: HashMap<String, (i64, f32)> = (i64::from(UNK) + 1..)
            .zip(lines)
            .map(|(token, line)| {
                let (piece, score) = line.split_once('\t').expect("a piece and its score");
                (piece.to_owned(), (token, score.parse().expect("a score")))
            })
            .collect();
        let longest = pieces.keys().map(String::len).max().unwrap_or(0);
        Self { pieces, longest }
    }

    /// Reads the `pieces` of a `ModelProto`, sentencepiece's protobuf message. A piece's token is
    /// its place in the list.
    fn parse(mut model: &[u8]) -> Option<Self> {
        let mut pieces = HashMap::new();
        let mut token = 0;
        while !model.is_empty() {
            let (1, Value::Bytes(mut entry)) = field(&mut model)? else {
                continue;
            };
            let (mut piece, mut score, mut kind) = ("", 0.0, NORMAL);
            while !entry.is_empty() {
                match field(&mut entry)? {
                    (1, Value::Bytes(text)) => piece = std::str::from_utf8(text).ok()?,
                    (2, Value::Bytes(value)) => score = f32::from_le_bytes(value.try_into().ok()?),
                    (3, Value::Number(value)) => kind = value,
                    _ => {}
                }
            }
            if kind == NORMAL {
                pieces.insert(piece.to_owned(), (token, score));
            }
            token += 1;
        }
        let longest = pieces.keys().map(String::len).max()?;
        Some(Self { pieces, longest })
    }

    /// The tokens of `text` between a begin and an end token, each with its piece, or `None` when
    /// a character is in no piece. Words must be separated by one space.
    pub fn encode(&self, text: &str) -> Option<Vec<(i64, String)>> {
        let mut tokens = self.split(text)?;
        tokens.insert(0, (BEGIN, String::new()));
        tokens.push((END, String::new()));
        Some(tokens)
    }

    /// The same without the begin and the end token.
    pub fn split(&self, text: &str) -> Option<Vec<(i64, String)>> {
        let text = format!("{SPACE}{}", text.replace(' ', SPACE));
        let mut best: Vec<Option<Step>> = vec![None; text.len() + 1];
        for start in 0..text.len() {
            let before = match best[start] {
                Some(step) => step.score,
                None if start == 0 => 0.0,
                None => continue,
            };
            for length in 1..=self.longest.min(text.len() - start) {
                let end = start + length;
                let piece = text
                    .get(start..end)
                    .and_then(|piece| self.pieces.get(piece));
                let Some(&(token, score)) = piece else {
                    continue;
                };
                let score = f64::from(score) + f64::from(before);
                if best[end].is_none_or(|step| score > f64::from(step.score)) {
                    let score = score as f32;
                    best[end] = Some(Step {
                        score,
                        start,
                        token,
                    });
                }
            }
        }
        let mut tokens = vec![];
        let mut end = text.len();
        while end > 0 {
            let step = best[end]?;
            tokens.push((step.token, text[step.start..end].to_owned()));
            end = step.start;
        }
        tokens.reverse();
        Some(tokens)
    }
}

enum Value<'a> {
    Number(u64),
    /// A string, a message or a number of fixed size.
    Bytes(&'a [u8]),
}

/// Takes the next field, its number and value, off a protobuf message.
fn field<'a>(message: &mut &'a [u8]) -> Option<(u64, Value<'a>)> {
    let key = varint(message)?;
    let length = match key & 7 {
        0 => return Some((key >> 3, Value::Number(varint(message)?))),
        1 => 8,
        2 => usize::try_from(varint(message)?).ok()?,
        5 => 4,
        _ => return None,
    };
    let (value, rest) = message.split_at_checked(length)?;
    *message = rest;
    Some((key >> 3, Value::Bytes(value)))
}

fn varint(message: &mut &[u8]) -> Option<u64> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let (&byte, rest) = message.split_first()?;
        *message = rest;
        value |= u64::from(byte & 0x7f) << shift;
        if byte < 0x80 {
            return Some(value);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A model of these pieces: text, score and type, after the three special ones.
    fn model(pieces: &[(&str, f32)]) -> Vec<u8> {
        let special = [("<unk>", 0.0, 2), ("<s>", 0.0, 3), ("</s>", 0.0, 3)];
        let normal = pieces.iter().map(|&(piece, score)| (piece, score, 1));
        let mut model = vec![];
        for (piece, score, kind) in special.into_iter().chain(normal) {
            let mut entry = vec![1 << 3 | 2, piece.len() as u8];
            entry.extend(piece.as_bytes());
            entry.push(2 << 3 | 5);
            entry.extend(score.to_le_bytes());
            entry.extend([3 << 3, kind]);
            model.extend([1 << 3 | 2, entry.len() as u8]);
            model.extend(entry);
        }
        // The trainer's settings, which are not needed.
        model.extend([2 << 3 | 2, 2, 24, 1]);
        model
    }

    /// The pieces of `english.model` for a row of the letter h, with their real scores.
    const ROW: [(&str, f32); 4] = [
        ("▁", -7.002_901_6),
        ("h", -8.990_416),
        ("▁h", -9.936_912),
        ("hhh", -13.350_981),
    ];

    #[test]
    fn a_tie_goes_the_way_of_the_reference() {
        let tokenizer = Tokenizer::parse(&model(&ROW)).unwrap();
        let split = |length: usize| -> Vec<String> {
            let tokens = tokenizer.encode(&"h".repeat(length)).unwrap();
            tokens.into_iter().map(|(_, piece)| piece).collect()
        };
        // What sentencepiece 0.2.0 answers. Scores added in FP32 put the single h elsewhere.
        assert_eq!(split(3), ["", "▁", "hhh", ""]);
        assert_eq!(split(5), ["", "▁h", "h", "hhh", ""]);
        assert_eq!(split(8), ["", "▁h", "hhh", "hhh", "h", ""]);
        assert_eq!(split(11), ["", "▁h", "hhh", "hhh", "hhh", "h", ""]);
    }

    #[test]
    fn tokens_count_every_piece_and_spaces_are_marked() {
        let tokenizer = Tokenizer::parse(&model(&ROW)).unwrap();
        let tokens = tokenizer.encode("h hhh").unwrap();
        let ids: Vec<i64> = tokens.iter().map(|(token, _)| *token).collect();
        assert_eq!(ids, [1, 5, 3, 6, 2]);
        assert!(tokenizer.encode("hah").is_none());
    }

    #[test]
    fn a_broken_model_is_refused() {
        let whole = model(&ROW);
        assert!(Tokenizer::parse(&whole[..whole.len() - 1]).is_none());
        assert!(Tokenizer::parse(b"").is_none());
        assert!(Tokenizer::parse(&[0xff; 32]).is_none());
    }
}
