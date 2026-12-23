//! relay-lipread: reads text from the lips with FLARE Large (RR-654).
//!
//! ```text
//! relay-lipread serve --socket <path> [--model-dir <dir>]
//! relay-lipread decode --input <tensors.safetensors> [--model-dir <dir>] [--beam N]
//! relay-lipread format [--model-dir <dir>]
//! ```
//!
//! `serve` is the service the app talks to (RR-656); see docs/specs/lipread-service-protocol.md.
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
    Clip, Model, Precision, Punctuator, Result, default_model_dir, serve, use_bundled_shaders,
};
use serde_json::json;

const USAGE: &str = "\
usage: relay-lipread serve --socket PATH [--model-dir DIR]
       relay-lipread decode --input TENSORS.safetensors [--model-dir DIR] [--beam N]
       relay-lipread format [--model-dir DIR] < LINES";

#[derive(Debug, PartialEq)]
enum Command {
    Serve { socket: PathBuf },
    Decode { input: PathBuf, beam: usize },
    Format,
}

struct Options {
    command: Command,
    model_dir: PathBuf,
}

fn options(args: &[String]) -> std::result::Result<Options, String> {
    let [command, rest @ ..] = args else {
        return Err("no command".to_owned());
    };
    let command = command.as_str();
    if !["serve", "decode", "format"].contains(&command) {
        return Err(format!("unknown command {command}"));
    }
    let (serve, decode) = (command == "serve", command == "decode");
    let (mut socket, mut input, mut model_dir, mut beam) = (None, None, None, 10);
    for pair in rest.chunks(2) {
        let [name, value] = pair else {
            return Err(format!("{} needs a value", pair[0]));
        };
        match name.as_str() {
            "--socket" if serve => socket = Some(PathBuf::from(value)),
            "--input" if decode => input = Some(PathBuf::from(value)),
            "--model-dir" => model_dir = Some(PathBuf::from(value)),
            "--beam" if decode => {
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
        command: if serve {
            Command::Serve {
                socket: socket.ok_or("--socket is required")?,
            }
        } else if decode {
            Command::Decode {
                input: input.ok_or("--input is required")?,
                beam,
            }
        } else {
            Command::Format
        },
        model_dir: model_dir.unwrap_or_else(default_model_dir),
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

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let options = match options(&args) {
        Ok(options) => options,
        Err(error) => {
            eprintln!("relay-lipread: {error}\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    let result = use_bundled_shaders().and_then(|()| match options.command {
        Command::Serve { socket } => serve(&socket, options.model_dir),
        Command::Decode { input, beam } => {
            decode(&input, &options.model_dir, beam).map(|result| println!("{result}"))
        }
        Command::Format => format(&options.model_dir),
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
        for (args, error) in [
            ("", "no command"),
            ("listen", "unknown command listen"),
            ("serve", "--socket is required"),
            ("serve --socket s --beam 4", "unrecognized argument: --beam"),
            ("decode", "--input is required"),
            ("format --input a", "unrecognized argument: --input"),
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
