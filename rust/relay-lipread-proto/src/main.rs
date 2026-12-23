//! RR-653: runs the FLARE Large encoder and decoder from Rust on one runtime, compares them
//! with the Python fixtures and times them. See spikes/lipread-runtime/REPORT.md.
//!
//!     relay-lipread-proto <encoder> <decoder> [--cases TEXT] [--runs N]
//!
//! Runtimes: mlx, mlx-f32, mlx-cpu, candle, candle-f32, candle-cpu, onnx-cpu and, as encoder
//! only, onnx-coreml-gpu, onnx-coreml-ane, onnx-coreml-all (a graph per clip length) and
//! onnx-coreml-any (one graph for every length, on the GPU).

#[cfg(feature = "candle")]
mod candle;
#[cfg(feature = "mlx")]
mod mlx;
#[cfg(feature = "onnx")]
mod onnx;
mod search;

use std::path::{Path, PathBuf};
use std::time::Instant;

use search::{Decoder, Encoder, Result, VOCAB, beam_search, log_softmax};
use serde::Deserialize;

#[derive(Deserialize)]
struct Index {
    prefix: Vec<u32>,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Case {
    name: String,
    frames: usize,
    beam4: Beam,
    beam10: Beam,
}

#[derive(Deserialize)]
struct Beam {
    tokens: Vec<u32>,
    text: String,
}

// Each runtime reads only one of the two.
#[allow(dead_code)]
struct Paths {
    model: PathBuf,
    onnx: PathBuf,
}

fn encoder(runtime: &str, paths: &Paths) -> Result<Box<dyn Encoder>> {
    Ok(match runtime {
        #[cfg(feature = "mlx")]
        "mlx" | "mlx-f32" | "mlx-cpu" => Box::new(mlx::MlxEncoder::load(&paths.model, runtime)?),
        #[cfg(feature = "candle")]
        "candle" | "candle-f32" | "candle-cpu" => {
            Box::new(candle::CandleEncoder::load(&paths.model, runtime)?)
        }
        #[cfg(feature = "onnx")]
        name if name.starts_with("onnx") => Box::new(onnx::OnnxEncoder::load(&paths.onnx, name)?),
        _ => return Err(format!("no encoder runtime {runtime} in this build").into()),
    })
}

fn decoder(runtime: &str, paths: &Paths) -> Result<Box<dyn Decoder>> {
    Ok(match runtime {
        #[cfg(feature = "mlx")]
        "mlx" | "mlx-f32" | "mlx-cpu" => Box::new(mlx::MlxDecoder::load(&paths.model, runtime)?),
        #[cfg(feature = "candle")]
        "candle" | "candle-f32" | "candle-cpu" => {
            Box::new(candle::CandleDecoder::load(&paths.model, runtime)?)
        }
        #[cfg(feature = "onnx")]
        "onnx-cpu" => Box::new(onnx::OnnxDecoder::load(&paths.onnx)?),
        _ => return Err(format!("no decoder runtime {runtime} in this build").into()),
    })
}

fn floats(file: &safetensors::SafeTensors, name: &str) -> Result<Vec<f32>> {
    let bytes = file.tensor(name)?.data();
    Ok(bytes
        .chunks_exact(4)
        .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
        .collect())
}

/// Largest and mean absolute difference.
fn difference(a: &[f32], b: &[f32]) -> (f32, f32) {
    assert_eq!(a.len(), b.len());
    let mut worst = 0f32;
    let mut sum = 0f64;
    for (x, y) in a.iter().zip(b) {
        let d = (x - y).abs();
        // A NaN must not pass as agreement.
        worst = if d.is_nan() {
            f32::INFINITY
        } else {
            worst.max(d)
        };
        sum += d as f64;
    }
    (worst, (sum / a.len() as f64) as f32)
}

fn text(tokens: &[u32], symbols: &[String]) -> String {
    let joined: String = tokens
        .iter()
        .filter(|&&t| t > 3)
        .map(|&t| symbols[t as usize - 4].as_str())
        .collect();
    joined.replace('\u{2581}', " ").trim().to_owned()
}

fn symbols(model: &Path) -> Result<Vec<String>> {
    let dict = std::fs::read_to_string(model.join("dict.wrd.txt"))?;
    Ok(dict
        .lines()
        .filter_map(|line| Some(line.rsplit_once(' ')?.0.to_owned()))
        .collect())
}

fn median(mut seconds: Vec<f64>) -> f64 {
    seconds.sort_by(f64::total_cmp);
    seconds[seconds.len() / 2]
}

/// The most memory this process has held, GPU buffers included, in bytes.
fn peak_footprint() -> u64 {
    // SAFETY: the call fills the struct it is given, and an all-zero one is valid.
    unsafe {
        let mut usage: libc::rusage_info_v4 = std::mem::zeroed();
        let pid = std::process::id() as libc::c_int;
        libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V4, (&raw mut usage).cast());
        usage.ri_lifetime_max_phys_footprint
    }
}

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [encoder_name, decoder_name, options @ ..] = &args[..] else {
        return Err(
            "usage: relay-lipread-proto <encoder> <decoder> [--cases TEXT] [--runs N]".into(),
        );
    };
    let option = |name: &str| {
        options
            .iter()
            .position(|o| o == name)
            .and_then(|i| options.get(i + 1))
    };
    let runs: usize = option("--runs").map_or(Ok(5), |n| n.parse())?;
    // Only the cases whose name contains this, such as "clip" or "04s".
    let cases = option("--cases").map_or("", String::as_str);
    let home = PathBuf::from(std::env::var("HOME")?);
    let cache = std::env::var_os("RELAY_LIPREAD_REFERENCE_DIR").map_or_else(
        || home.join("Library/Caches/relay-runner/lipread-reference"),
        PathBuf::from,
    );
    let model = std::env::var_os("RELAY_LIPREAD_MODEL_DIR").map_or_else(
        || home.join("Library/Application Support/relay-runner/models/lipread"),
        PathBuf::from,
    );
    let symbols = symbols(&model)?;
    let paths = Paths {
        model,
        onnx: cache.join("onnx"),
    };
    let index: Index = serde_json::from_slice(&std::fs::read(cache.join("fixtures/index.json"))?)?;

    let started = Instant::now();
    let mut encoder = encoder(encoder_name, &paths)?;
    let mut decoder = decoder(decoder_name, &paths)?;
    // The first inference compiles shaders and faults the weights in, so it belongs to the load.
    let warm = vec![0f32; 50 * 88 * 88];
    let encoded = encoder.encode(&warm, &warm, 50)?;
    beam_search(decoder.as_mut(), &encoded, 50, 1)?;
    println!(
        "{encoder_name} + {decoder_name}: loaded and warm in {:.2} s",
        started.elapsed().as_secs_f64()
    );

    let mut identical = true;
    for case in index.cases.iter().filter(|c| c.name.contains(cases)) {
        let data = std::fs::read(cache.join(format!("fixtures/{}.safetensors", case.name)))?;
        let file = safetensors::SafeTensors::deserialize(&data)?;
        let (lip, face) = (floats(&file, "lip")?, floats(&file, "face")?);
        let reference = floats(&file, "encoder")?;

        // The first run of a new length is timed apart: some runtimes compile per shape.
        let mut encode = vec![];
        let mut encoded = vec![];
        for _ in 0..=runs {
            let start = Instant::now();
            encoded = encoder.encode(&lip, &face, case.frames)?;
            encode.push(start.elapsed().as_secs_f64());
        }
        let first = encode.remove(0);
        let mut decode = vec![];
        let mut tokens = vec![];
        for _ in 0..runs {
            let start = Instant::now();
            tokens = beam_search(decoder.as_mut(), &encoded, case.frames, 10)?;
            decode.push(start.elapsed().as_secs_f64());
        }
        let tokens4 = beam_search(decoder.as_mut(), &encoded, case.frames, 4)?;

        decoder.start(&reference, case.frames)?;
        let mut scores = vec![];
        for (i, &token) in index.prefix.iter().enumerate() {
            let logits = decoder.step(&[token], i + 1, &[0])?;
            assert_eq!(logits.len(), VOCAB);
            scores.extend(log_softmax(&logits));
        }
        let (encoder_worst, encoder_mean) = difference(&encoded, &reference);
        let (scores_worst, _) = difference(&scores, &floats(&file, "prefix_logprobs")?);
        let same = tokens == case.beam10.tokens && tokens4 == case.beam4.tokens;
        identical &= same;
        let (encode, decode) = (median(encode), median(decode));
        println!(
            "{:14} encode {encode:.3} s (first {first:.3})  decode {decode:.3} s  total {:.3} s  encoder max {encoder_worst:.5} mean {encoder_mean:.6}  scores max {scores_worst:.5}  tokens {}",
            case.name,
            encode + decode,
            if same { "identical" } else { "DIFFER" },
        );
        if !same {
            println!(
                "  beam 10 expected {:?}\n               got {:?}",
                case.beam10.text,
                text(&tokens, &symbols)
            );
            println!(
                "  beam 4  expected {:?}\n               got {:?}",
                case.beam4.text,
                text(&tokens4, &symbols)
            );
        }
    }
    println!(
        "peak memory footprint {:.2} GB",
        peak_footprint() as f64 / 1e9
    );
    if !identical {
        return Err("decoded tokens differ from the reference".into());
    }
    Ok(())
}
