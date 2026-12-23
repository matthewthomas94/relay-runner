//! relay-lipread: reads text from the lips with FLARE Large (RR-654).
//!
//! ```text
//! relay-lipread decode --input <tensors.safetensors> [--model-dir <dir>] [--beam N]
//! ```
//!
//! `decode` checks the model on one clip. The input holds the tensors `lip` and `face`, as the
//! fixtures of scripts/lipread/reference.py do; either may be missing. It prints one JSON
//! object. `load_seconds` includes a first inference on blank frames, which compiles shaders.

use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Instant;

use relay_lipread::{Clip, Model, Precision, Result, default_model_dir};
use serde_json::json;

const USAGE: &str =
    "usage: relay-lipread decode --input TENSORS.safetensors [--model-dir DIR] [--beam N]";

struct Options {
    input: PathBuf,
    model_dir: PathBuf,
    beam: usize,
}

fn options(args: &[String]) -> std::result::Result<Options, String> {
    let [command, rest @ ..] = args else {
        return Err("no command".to_owned());
    };
    if command != "decode" {
        return Err(format!("unknown command {command}"));
    }
    let (mut input, mut model_dir, mut beam) = (None, None, 10);
    for pair in rest.chunks(2) {
        let [name, value] = pair else {
            return Err(format!("{} needs a value", pair[0]));
        };
        match name.as_str() {
            "--input" => input = Some(PathBuf::from(value)),
            "--model-dir" => model_dir = Some(PathBuf::from(value)),
            "--beam" => {
                beam = value
                    .parse()
                    .ok()
                    .filter(|beam| (1..=100).contains(beam))
                    .ok_or_else(|| format!("--beam must be 1 to 100, not {value}"))?;
            }
            _ => return Err(format!("unrecognized argument: {name}")),
        }
    }
    Ok(Options {
        input: input.ok_or("--input is required")?,
        model_dir: model_dir.unwrap_or_else(default_model_dir),
        beam,
    })
}

fn decode(input: &Path, model_dir: &Path, beam: usize) -> Result<serde_json::Value> {
    let clip = Clip::load(input)?;
    let started = Instant::now();
    let model = Model::load(model_dir, Precision::Half)?;
    model.warm_up()?;
    let load_seconds = started.elapsed().as_secs_f64();
    let started = Instant::now();
    let features = model.encode(&clip)?;
    let encode_seconds = started.elapsed().as_secs_f64();
    let started = Instant::now();
    let tokens = model
        .decode(&features, beam, &|| false)?
        .unwrap_or_default();
    let decode_seconds = started.elapsed().as_secs_f64();
    Ok(json!({
        "text": model.text(&tokens),
        "tokens": tokens,
        "frames": features.frames,
        "beam": beam,
        "load_seconds": load_seconds,
        "encode_seconds": encode_seconds,
        "decode_seconds": decode_seconds,
    }))
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let options = match options(&args) {
        Ok(options) => options,
        Err(error) => {
            eprintln!("relay-lipread: {error}\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    match decode(&options.input, &options.model_dir, options.beam) {
        Ok(result) => {
            println!("{result}");
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("relay-lipread: {error}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &str) -> std::result::Result<Options, String> {
        let args: Vec<String> = args.split_whitespace().map(str::to_owned).collect();
        options(&args)
    }

    #[test]
    fn options_are_read_and_bad_ones_refused() {
        let options = parse("decode --input a.safetensors --model-dir m --beam 4").unwrap();
        assert_eq!(options.input, Path::new("a.safetensors"));
        assert_eq!(options.model_dir, Path::new("m"));
        assert_eq!(options.beam, 4);
        assert_eq!(parse("decode --input a").unwrap().beam, 10);
        for (args, error) in [
            ("", "no command"),
            ("serve", "unknown command serve"),
            ("decode", "--input is required"),
            ("decode --input", "--input needs a value"),
            (
                "decode --input a --beam 0",
                "--beam must be 1 to 100, not 0",
            ),
            ("decode --input a --wide 1", "unrecognized argument: --wide"),
        ] {
            assert_eq!(parse(args).err().as_deref(), Some(error), "{args}");
        }
    }
}
