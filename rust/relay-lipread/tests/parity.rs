//! The model against the Python reference: the fixtures of scripts/lipread/reference.py.
//! Skipped with a message when the model or the fixtures are not on this Mac, as in CI.
//!
//!     cargo test --release --locked -p relay-lipread --test parity -- --nocapture
//!
//! RELAY_LIPREAD_REFERENCE_DIR   the reference cache, by default
//!                               ~/Library/Caches/relay-runner/lipread-reference
//! RELAY_LIPREAD_TEST_FP32=1     run in FP32 against tighter limits: if FP16 fails and this
//!                               passes, the cause is rounding and not the port

use std::path::PathBuf;
use std::time::Instant;

use relay_lipread::{Clip, Features, Model, Precision, default_model_dir, load_tensors};
use serde_json::Value;

fn reference_dir() -> PathBuf {
    std::env::var_os("RELAY_LIPREAD_REFERENCE_DIR").map_or_else(
        || {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("Library/Caches/relay-runner/lipread-reference")
        },
        PathBuf::from,
    )
}

/// Largest and mean absolute difference.
fn difference(a: &[f32], b: &[f32]) -> (f32, f32) {
    assert_eq!(a.len(), b.len());
    let differences = a.iter().zip(b).map(|(x, y)| (x - y).abs());
    let worst = differences.clone().fold(0f32, |worst, d| {
        // A NaN must not pass as agreement.
        if d.is_nan() {
            f32::INFINITY
        } else {
            worst.max(d)
        }
    });
    let sum: f64 = differences.map(f64::from).sum();
    (worst, (sum / a.len() as f64) as f32)
}

fn log_softmax(logits: &[f32]) -> Vec<f32> {
    let max = logits.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let sum: f32 = logits.iter().map(|x| (x - max).exp()).sum();
    logits.iter().map(|x| x - max - sum.ln()).collect()
}

fn tokens(value: &Value) -> Vec<u32> {
    let list = value.as_array().expect("a token list");
    list.iter()
        .map(|token| token.as_u64().unwrap() as u32)
        .collect()
}

// One test, because the model stays on the thread that loaded it.
#[test]
fn every_fixture_matches_the_python_reference() {
    let (model_dir, fixtures) = (default_model_dir(), reference_dir().join("fixtures"));
    for needed in [
        model_dir.join("encoder.safetensors"),
        fixtures.join("index.json"),
    ] {
        if !needed.exists() {
            eprintln!(
                "skipped: {} is missing; see docs/specs/lipread-pipeline.md",
                needed.display()
            );
            return;
        }
    }
    let full = std::env::var("RELAY_LIPREAD_TEST_FP32").is_ok_and(|value| value == "1");
    // The limits in spikes/lipread-runtime/REPORT.md.
    let (precision, worst_limit, mean_limit) = if full {
        (Precision::Full, 0.0001, 0.0001)
    } else {
        (Precision::Half, 0.03, 0.001)
    };
    let model = Model::load(&model_dir, precision).unwrap();
    let index: Value =
        serde_json::from_slice(&std::fs::read(fixtures.join("index.json")).unwrap()).unwrap();
    let prefix = tokens(&index["prefix"]);
    let mut failures = vec![];
    for case in index["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let path = fixtures.join(format!("{name}.safetensors"));
        let expected = load_tensors(&path).unwrap();
        let floats = |tensor: &str| expected[tensor].to_vec_cast::<f32>().unwrap();
        let clip = Clip::load(&path).unwrap();

        let started = Instant::now();
        let features = model.encode(&clip).unwrap();
        let encode = started.elapsed().as_secs_f64();
        let reference = floats("encoder");
        let (worst, mean) = difference(&features.values, &reference);

        // The decoder alone, on the reference's own features and a fixed sequence of tokens.
        let reference = Features {
            values: reference,
            frames: features.frames,
        };
        let mut scorer = model.scorer(&reference).unwrap();
        let scores: Vec<f32> = (1..)
            .zip(&prefix)
            .flat_map(|(step, &token)| log_softmax(&scorer.step(&[token], step, &[0]).unwrap()))
            .collect();
        let (scores_worst, _) = difference(&scores, &floats("prefix_logprobs"));

        println!(
            "{name}: encoder max {worst:.6} mean {mean:.7}, scores max {scores_worst:.6}, \
             encode {encode:.3} s"
        );
        if worst > worst_limit || mean > mean_limit || scores_worst > worst_limit {
            failures.push(format!("{name}: outside the tolerance"));
        }
        for beam in [4, 10] {
            let expected = &case[format!("beam{beam}")];
            let started = Instant::now();
            let found = model.decode(&features, beam, &|| false).unwrap().unwrap();
            let decode = started.elapsed().as_secs_f64();
            let text = model.text(&found);
            println!("  beam {beam}: {decode:.3} s, {text:?}");
            if found != tokens(&expected["tokens"]) || text != expected["text"] {
                failures.push(format!(
                    "{name}, beam {beam}: expected {}",
                    expected["text"]
                ));
            }
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}
