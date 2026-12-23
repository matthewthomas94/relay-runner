//! Punctuation against the Python reference: `punctuation.json` of scripts/lipread/reference.py.
//! Skipped with a message when the model or the fixtures are not on this Mac, as in CI.
//!
//!     cargo test --release --locked -p relay-lipread --test punctuation -- --nocapture
//!
//! RELAY_LIPREAD_REFERENCE_DIR   the reference cache, by default
//!                               ~/Library/Caches/relay-runner/lipread-reference

use std::path::PathBuf;
use std::time::Instant;

use relay_lipread::{Punctuator, default_model_dir};
use serde_json::Value;

#[test]
fn every_sentence_matches_the_python_reference() {
    let cache = std::env::var_os("RELAY_LIPREAD_REFERENCE_DIR").map_or_else(
        || {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("Library/Caches/relay-runner/lipread-reference")
        },
        PathBuf::from,
    );
    let (model_dir, fixtures) = (default_model_dir(), cache.join("fixtures/punctuation.json"));
    if !Punctuator::is_installed(&model_dir) || !fixtures.exists() {
        eprintln!(
            "skipped: {} has no punctuation model or {} is missing; see docs/specs/lipread-pipeline.md",
            model_dir.display(),
            fixtures.display()
        );
        return;
    }
    // A released model can be loaded again.
    drop(Punctuator::load(&model_dir).unwrap());
    let started = Instant::now();
    let mut punctuator = Punctuator::load(&model_dir).unwrap();
    println!("loaded in {:.3} s", started.elapsed().as_secs_f64());

    let cases: Vec<Value> = serde_json::from_slice(&std::fs::read(&fixtures).unwrap()).unwrap();
    assert!(!cases.is_empty());
    let mut failures = vec![];
    for case in &cases {
        let text = case["text"].as_str().unwrap();
        let tokens = punctuator.tokens(text).unwrap();
        if case["ids"] != serde_json::json!(tokens) {
            failures.push(format!("{text:?}: tokens {tokens:?}"));
        }
        let formatted = punctuator.format(text).unwrap();
        if case["formatted"] != formatted {
            failures.push(format!("{text:?}: text {formatted:?}"));
        }
    }
    println!("{} sentences", cases.len());
    assert!(failures.is_empty(), "{failures:#?}");

    let words = "where are you going tonight i would like to know ";
    for (count, repeat) in [(10, 1), (60, 6)] {
        let text = words.repeat(repeat);
        let runs = (0..20).map(|_| {
            let started = Instant::now();
            assert_ne!(punctuator.format(text.trim_end()).unwrap(), text.trim_end());
            started.elapsed()
        });
        let mut runs: Vec<_> = runs.collect();
        runs.sort();
        println!("{count} words: {:.1} ms", runs[10].as_secs_f64() * 1e3);
    }
}
