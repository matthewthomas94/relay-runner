//! relay-lipread: reads text from the lips with FLARE Large (RR-654).
//!
//! ```text
//! relay-lipread serve --socket <path> [--model-dir <dir>] [--calibration-dir <dir>]
//! relay-lipread record --socket <path> [--calibration-dir <dir>]
//! relay-lipread train [--model-dir <dir>] [--calibration-dir <dir>]
//! relay-lipread compare [--model-dir <dir>] [--calibration-dir <dir>]
//! relay-lipread calibration [--model-dir <dir>] [--calibration-dir <dir>]
//! relay-lipread delete-calibration [--calibration-dir <dir>]
//! relay-lipread sentences
//! relay-lipread decode --input <tensors.safetensors> [--model-dir <dir>] [--beam N]
//! relay-lipread format [--model-dir <dir>]
//! ```
//!
//! `serve` is the service the app talks to (RR-656); see docs/specs/lipread-service-protocol.md.
//!
//! `record`, `train`, `compare`, `calibration`, `delete-calibration` and `sentences` make a
//! personal adapter for the user's own lips (RR-664); see docs/specs/lipread-calibration.md.
//!
//! `decode` checks the model on one clip. The input holds the tensors `lip` and `face`, as the
//! fixtures of scripts/lipread/reference.py do; either may be missing. It prints one JSON
//! object. `load_seconds` includes a first inference on blank frames, which compiles shaders.
//!
//! `format` checks the punctuation model (RR-660): it prints every line of standard input
//! punctuated. Unlike the service it fails when the model is missing.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Instant;

use relay_lipread::{
    Clip, Model, Precision, Punctuator, Result, SENTENCES, Store, compare, default_calibration_dir,
    default_model_dir, delete, record, serve, status, train, use_bundled_shaders,
};
use serde_json::json;

const USAGE: &str = "\
usage: relay-lipread serve --socket PATH [--model-dir DIR] [--calibration-dir DIR]
       relay-lipread record --socket PATH [--calibration-dir DIR]
       relay-lipread train [--model-dir DIR] [--calibration-dir DIR]
       relay-lipread compare [--model-dir DIR] [--calibration-dir DIR]
       relay-lipread calibration [--model-dir DIR] [--calibration-dir DIR]
       relay-lipread delete-calibration [--calibration-dir DIR]
       relay-lipread sentences
       relay-lipread decode --input TENSORS.safetensors [--model-dir DIR] [--beam N]
       relay-lipread format [--model-dir DIR] < LINES";

#[derive(Debug, PartialEq)]
enum Command {
    Serve { socket: PathBuf },
    Record { socket: PathBuf },
    Train,
    Compare,
    Calibration,
    DeleteCalibration,
    Sentences,
    Decode { input: PathBuf, beam: usize },
    Format,
}

struct Options {
    command: Command,
    model_dir: PathBuf,
    calibration_dir: PathBuf,
}

fn options(args: &[String]) -> std::result::Result<Options, String> {
    let [command, rest @ ..] = args else {
        return Err("no command".to_owned());
    };
    let command = command.as_str();
    let takes: &[&str] = match command {
        "serve" => &["--socket", "--model-dir", "--calibration-dir"],
        "record" => &["--socket", "--calibration-dir"],
        "train" | "compare" | "calibration" => &["--model-dir", "--calibration-dir"],
        "delete-calibration" => &["--calibration-dir"],
        "sentences" => &[],
        "decode" => &["--input", "--model-dir", "--beam"],
        "format" => &["--model-dir"],
        _ => return Err(format!("unknown command {command}")),
    };
    let (mut socket, mut input, mut model_dir, mut calibration_dir) = (None, None, None, None);
    let mut beam = 10;
    for pair in rest.chunks(2) {
        let [name, value] = pair else {
            return Err(format!("{} needs a value", pair[0]));
        };
        if !takes.contains(&name.as_str()) {
            return Err(format!("unrecognized argument: {name}"));
        }
        let path = Some(PathBuf::from(value));
        match name.as_str() {
            "--socket" => socket = path,
            "--input" => input = path,
            "--model-dir" => model_dir = path,
            "--calibration-dir" => calibration_dir = path,
            _ => {
                beam = value
                    .parse()
                    .ok()
                    .filter(|beam| (1..=100).contains(beam))
                    .ok_or_else(|| format!("--beam must be 1 to 100, not {value}"))?;
            }
        }
    }
    let socket = socket.ok_or("--socket is required");
    Ok(Options {
        command: match command {
            "serve" => Command::Serve { socket: socket? },
            "record" => Command::Record { socket: socket? },
            "train" => Command::Train,
            "compare" => Command::Compare,
            "calibration" => Command::Calibration,
            "delete-calibration" => Command::DeleteCalibration,
            "sentences" => Command::Sentences,
            "decode" => Command::Decode {
                input: input.ok_or("--input is required")?,
                beam,
            },
            _ => Command::Format,
        },
        model_dir: model_dir.unwrap_or_else(default_model_dir),
        calibration_dir: calibration_dir.unwrap_or_else(default_calibration_dir),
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

fn format(model_dir: &Path) -> Result<()> {
    let mut punctuator = Punctuator::load(model_dir)?;
    let mut output = std::io::stdout().lock();
    for line in std::io::stdin().lines() {
        writeln!(output, "{}", punctuator.format(&line?)?)?;
    }
    Ok(())
}

fn sentences() -> serde_json::Value {
    let sentence = |s: &relay_lipread::Sentence| json!({"text": s.text, "test": s.test});
    SENTENCES.iter().map(sentence).collect()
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
    let store = Store::new(options.calibration_dir);
    let model_dir = options.model_dir;
    let result = use_bundled_shaders().and_then(|()| match options.command {
        Command::Serve { socket } => serve(&socket, model_dir, store),
        Command::Record { socket } => record(&socket, store),
        // They say themselves what went wrong.
        Command::Train => std::process::exit(train(&store, &model_dir)),
        Command::Compare => std::process::exit(compare(&store, &model_dir)),
        Command::Calibration => status(&store, &model_dir).map(|status| println!("{status}")),
        Command::DeleteCalibration => delete(&store),
        Command::Sentences => {
            println!("{}", sentences());
            Ok(())
        }
        Command::Decode { input, beam } => {
            decode(&input, &model_dir, beam).map(|result| println!("{result}"))
        }
        Command::Format => format(&model_dir),
    });
    match result {
        Ok(()) => ExitCode::SUCCESS,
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
        let input = PathBuf::from("a.safetensors");
        assert_eq!(options.command, Command::Decode { input, beam: 4 });
        assert_eq!(options.model_dir, Path::new("m"));
        let input = PathBuf::from("a");
        assert_eq!(
            parse("decode --input a").unwrap().command,
            Command::Decode { input, beam: 10 }
        );
        let options = parse("serve --socket s --model-dir m").unwrap();
        let socket = PathBuf::from("s");
        assert_eq!(options.command, Command::Serve { socket });
        assert_eq!(options.model_dir, Path::new("m"));
        let options = parse("format --model-dir m").unwrap();
        assert_eq!(options.command, Command::Format);
        assert_eq!(options.model_dir, Path::new("m"));
        let options = parse("train --model-dir m --calibration-dir c").unwrap();
        assert_eq!(options.command, Command::Train);
        assert_eq!(options.model_dir, Path::new("m"));
        assert_eq!(options.calibration_dir, Path::new("c"));
        for (args, error) in [
            ("", "no command"),
            ("listen", "unknown command listen"),
            ("serve", "--socket is required"),
            ("serve --socket s --beam 4", "unrecognized argument: --beam"),
            ("decode", "--input is required"),
            ("format --input a", "unrecognized argument: --input"),
            ("record", "--socket is required"),
            (
                "record --socket s --model-dir m",
                "unrecognized argument: --model-dir",
            ),
            (
                "decode --input a --calibration-dir c",
                "unrecognized argument: --calibration-dir",
            ),
            ("train --socket s", "unrecognized argument: --socket"),
            ("sentences --test 1", "unrecognized argument: --test"),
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
