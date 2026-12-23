//! The model directory: where it is, whether it is whole, and the dictionary in it.

use std::path::{Path, PathBuf};

use crate::Result;
use crate::search::{UNK, VOCAB};

pub const ENCODER: &str = "encoder.safetensors";
pub const DECODER: &str = "decoder.safetensors";
const DICTIONARY: &str = "dict.wrd.txt";

/// The files the model needs, with the sizes in docs/specs/lipread-pipeline.md.
const FILES: [(&str, u64); 4] = [
    (ENCODER, 686_293_816),
    (DECODER, 114_976_376),
    ("manifest.json", 1_030),
    (DICTIONARY, 9_801),
];

/// `RELAY_LIPREAD_MODEL_DIR`, else the folder the app installs the model in.
pub fn default_model_dir() -> PathBuf {
    let set = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty());
    set("RELAY_LIPREAD_MODEL_DIR").map_or_else(
        || {
            PathBuf::from(set("HOME").unwrap_or_default())
                .join("Library/Application Support/relay-runner/models/lipread")
        },
        PathBuf::from,
    )
}

/// Fails, naming the file, when one is missing or not the size it should be: a download that
/// stopped half way.
pub fn check(model_dir: &Path) -> Result<()> {
    for (name, expected) in FILES {
        let path = model_dir.join(name);
        let size = std::fs::metadata(&path)
            .map_err(|error| format!("lip-reading model file {}: {error}", path.display()))?
            .len();
        if size != expected {
            return Err(format!(
                "lip-reading model file {} has {size} bytes instead of {expected}",
                path.display()
            )
            .into());
        }
    }
    Ok(())
}

/// The text of every token, ported from Speechless `Engine/flare/small_decoder.py` (MIT).
pub struct Symbols(Vec<String>);

impl Symbols {
    pub fn load(model_dir: &Path) -> Result<Self> {
        let path = model_dir.join(DICTIONARY);
        std::fs::read_to_string(&path)
            .map_err(Into::into)
            .and_then(|text| Self::parse(&text))
            .map_err(|error| format!("{}: {error}", path.display()).into())
    }

    /// One `piece count` per line, in token order after the special tokens.
    fn parse(dictionary: &str) -> Result<Self> {
        let pieces: Vec<String> = dictionary
            .lines()
            .filter_map(|line| Some(line.rsplit_once(' ')?.0.to_owned()))
            .collect();
        let expected = VOCAB - (UNK as usize + 1);
        if pieces.len() != expected {
            return Err(format!("{} pieces instead of {expected}", pieces.len()).into());
        }
        Ok(Self(pieces))
    }

    /// The pieces joined, with `▁` as a space. Special and unknown tokens have no text.
    pub fn text(&self, tokens: &[u32]) -> String {
        let piece = |&token: &u32| self.0.get((token as usize).checked_sub(UNK as usize + 1)?);
        let joined: String = tokens
            .iter()
            .filter_map(piece)
            .map(String::as_str)
            .collect();
        joined.replace('\u{2581}', " ").trim().to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dictionary(first: &[&str]) -> String {
        let filler = (first.len()..996).map(|i| format!("x{i} 1\n"));
        first
            .iter()
            .map(|piece| format!("{piece} 1\n"))
            .chain(filler)
            .collect()
    }

    #[test]
    fn tokens_become_text() {
        let symbols =
            Symbols::parse(&dictionary(&["s", "▁the", "▁cat", "'", "▁a b"])).expect("a dictionary");
        assert_eq!(symbols.text(&[5, 6, 7, 4]), "the cat's");
        assert_eq!(symbols.text(&[0, 5, 1, 2, 3, 6, 999, 1000]), "the catx995");
        // Only the last space of a line separates the count.
        assert_eq!(symbols.text(&[8]), "a b");
        assert_eq!(symbols.text(&[]), "");
    }

    #[test]
    fn a_short_dictionary_is_refused() {
        let error = Symbols::parse("s 1\n▁the 1\n").err().unwrap().to_string();
        assert_eq!(error, "2 pieces instead of 996");
    }

    #[test]
    fn a_missing_or_partial_file_is_named() {
        let dir = std::env::temp_dir().join(format!("relay-lipread-files-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let missing = check(&dir).unwrap_err().to_string();
        std::fs::write(dir.join(ENCODER), b"half").unwrap();
        let partial = check(&dir).unwrap_err().to_string();
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(
            missing.contains("encoder.safetensors: No such file"),
            "{missing}"
        );
        assert!(
            partial.ends_with("encoder.safetensors has 4 bytes instead of 686293816"),
            "{partial}"
        );
    }
}
