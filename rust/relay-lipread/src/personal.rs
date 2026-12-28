//! The commands of lip calibration that need the model: training a personal adapter and testing
//! it, and comparing numbers of sentences. Each is a process of its own at low priority. What
//! they say is described in docs/specs/lipread-calibration.md; the text of a sentence is never
//! part of it.

use std::collections::HashSet;
use std::io::Write;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::adapter::Factors;
use crate::calibration::{Scores, Store, Take, encoder_digest};
use crate::capture::clip;
use crate::files::ModelUse;
use crate::service::FINAL_BEAM;
use crate::text;
use crate::training::{Lesson, Random, Trainer};
use crate::wire::{
    PROTOCOL, environment, exit, is_test_mode, milliseconds, spawn, stopped, watch_signals,
};
use crate::{BUFFER_CACHE_BYTES, Model, Precision, Result};

/// Different sentences that must have been recorded before training is worth anything.
const FEWEST_TEST: usize = 8;
const FEWEST_PRACTICE: usize = 6;
/// The numbers of practice sentences to compare, and how many trainings of each. Those of 20
/// have the same sentences, but training twice on them does not give the same adapter either.
const COMPARED: [(usize, usize); 3] = [(6, 3), (12, 3), (20, 3)];

/// Exit statuses.
const DONE: i32 = 0;
const FAILED: i32 = 1;
const STOPPED: i32 = 3;

/// Why a command ended without a result.
enum Problem {
    /// The code and the message of an `error` event.
    Error(&'static str, String),
    /// Live reading wants the model.
    LiveReading,
}

impl<E: Into<crate::Error>> From<E> for Problem {
    fn from(error: E) -> Self {
        Self::Error("training_failed", error.into().to_string())
    }
}

type Outcome<T> = std::result::Result<T, Problem>;

/// Standard output. Whoever holds it also keeps the process from being stopped, so that
/// neither a line nor what is stored is ever half written.
#[derive(Clone, Default)]
struct Output(Arc<Mutex<()>>);

impl Output {
    fn hold(&self) -> MutexGuard<'_, ()> {
        self.0.lock().expect("no thread panics with the output")
    }

    fn say(&self, event: &Value) {
        self.line(&event.to_string());
    }

    fn line(&self, line: &str) {
        let _held = self.hold();
        // With nobody to read it the result still counts.
        let _ = writeln!(std::io::stdout(), "{line}");
    }

    /// Ends the process as soon as it is asked to, whatever the model is doing.
    fn stop_when_asked(&self, say: fn(&Value) -> String) -> std::io::Result<()> {
        let parent = watch_signals();
        let output = self.clone();
        spawn("stop", move || {
            while !stopped(parent) {
                std::thread::sleep(Duration::from_millis(20));
            }
            let _held = output.hold();
            let event = json!({"event": "stopped", "reason": "request"});
            let _ = writeln!(std::io::stdout(), "{}", say(&event));
            exit(STOPPED);
        })?;
        Ok(())
    }
}

/// The takes to train on and to test with, and what does both.
struct Class {
    practice: Vec<(String, Lesson)>,
    test: Vec<Take>,
}

impl Class {
    fn load(store: &Store) -> Outcome<Self> {
        let entries = store.entries()?;
        let distinct = |test: bool| -> HashSet<&str> {
            let of_kind = entries.iter().filter(|entry| entry.test == test);
            of_kind.map(|entry| entry.text.as_str()).collect()
        };
        let (tested, mut practiced) = (distinct(true), distinct(false));
        // Whatever a take says, a sentence that is tested is never trained on.
        practiced.retain(|text| !tested.contains(text));
        if tested.len() < FEWEST_TEST || practiced.len() < FEWEST_PRACTICE {
            let message = format!(
                "There are {} practice and {} test sentences; at least {FEWEST_PRACTICE} and \
                 {FEWEST_TEST} are needed.",
                practiced.len(),
                tested.len()
            );
            return Err(Problem::Error("not_enough_sentences", message));
        }
        let mut class = Self {
            practice: vec![],
            test: vec![],
        };
        for entry in &entries {
            if entry.test {
                class.test.push(store.load(entry.number)?);
            } else if practiced.contains(entry.text.as_str()) {
                let take = store.load(entry.number)?;
                let tokens = text::tokens(&take.text).ok_or("a sentence has no tokens")?;
                let crops = take.crops;
                class.practice.push((take.text, Lesson { crops, tokens }));
            }
        }
        Ok(class)
    }

    fn words(&self) -> usize {
        self.test
            .iter()
            .map(|take| text::word_count(&take.text))
            .sum()
    }

    fn sentences(&self) -> Vec<&str> {
        let mut sentences: Vec<&str> = self.practice.iter().map(|(text, _)| &text[..]).collect();
        sentences.sort_unstable();
        sentences.dedup();
        sentences
    }

    fn lessons(&self, sentences: &[&str]) -> Vec<&Lesson> {
        let chosen = self.practice.iter();
        chosen
            .filter(|(text, _)| sentences.contains(&&text[..]))
            .map(|(_, lesson)| lesson)
            .collect()
    }
}

/// An adapter that has been trained but not tested.
enum Trained {
    Factors(Factors),
    /// Test mode's stand-in: how many words it gets wrong.
    Stand(usize),
}

/// The model, or its stand-in in test mode.
struct Teacher<'a> {
    model_dir: &'a Path,
    in_use: ModelUse,
    trainer: Option<Trainer>,
}

impl<'a> Teacher<'a> {
    fn new(model_dir: &'a Path) -> Outcome<Self> {
        let Some(in_use) = ModelUse::training(model_dir)? else {
            let message = "The lip-reading model is in use.".to_owned();
            return Err(Problem::Error("model_in_use", message));
        };
        if !is_test_mode() {
            crate::files::check(model_dir)
                .map_err(|error| Problem::Error("model_unavailable", error.to_string()))?;
            mlx_rs::memory::set_cache_limit(BUFFER_CACHE_BYTES)?;
        }
        Ok(Self {
            model_dir,
            in_use,
            trainer: None,
        })
    }

    fn give_way(&self) -> Outcome<()> {
        if self.in_use.is_live_waiting()? {
            return Err(Problem::LiveReading);
        }
        Ok(())
    }

    /// The words that the standard model, or one with this adapter, gets wrong in the test. It is
    /// the model `serve` reads with, at the beam of its final texts.
    fn errors(
        &self,
        takes: &[Take],
        trained: Option<&Trained>,
        step: &mut dyn FnMut(f64),
    ) -> Outcome<usize> {
        let factors = match trained {
            Some(Trained::Stand(errors)) => return Ok(*errors),
            None if is_test_mode() => return Ok(number("RELAY_LIPREAD_TEST_STANDARD_ERRORS", 6)),
            Some(Trained::Factors(factors)) => Some(factors),
            None => None,
        };
        let mut model = Model::load(self.model_dir, Precision::Half)?;
        if let Some(factors) = factors {
            model.personalize(factors)?;
        }
        let mut errors = 0;
        for (done, take) in (1..).zip(takes) {
            self.give_way()?;
            let features = model.encode(&clip(&take.crops))?;
            let tokens = model.decode(&features, FINAL_BEAM, &|| false)?;
            errors += text::word_errors(&take.text, &model.text(&tokens.unwrap_or_default()));
            step(f64::from(done) / takes.len() as f64);
        }
        Ok(errors)
    }

    fn train(
        &mut self,
        lessons: &[&Lesson],
        seed: u64,
        step: &mut dyn FnMut(f64),
    ) -> Outcome<Trained> {
        if is_test_mode() {
            let pause = milliseconds("RELAY_LIPREAD_TEST_TRAIN_MS") / 10;
            for tenth in 1..=10 {
                std::thread::sleep(pause);
                self.give_way()?;
                step(f64::from(tenth) / 10.0);
            }
            let errors = number("RELAY_LIPREAD_TEST_PERSONAL_ERRORS", 2);
            return Ok(Trained::Stand(errors));
        }
        let trainer = match &mut self.trainer {
            Some(trainer) => trainer,
            empty => empty.insert(Trainer::load(self.model_dir)?),
        };
        let in_use = &self.in_use;
        let factors = trainer.fit(lessons, seed, &mut |done| {
            step(done);
            in_use.is_live_waiting().unwrap_or(false)
        })?;
        match factors {
            Some(factors) => Ok(Trained::Factors(factors)),
            None => Err(Problem::LiveReading),
        }
    }
}

/// A number from the environment, for test mode.
fn number(name: &str, default: usize) -> usize {
    environment(name)
        .and_then(|value| value.parse().ok())
        .unwrap_or(default)
}

fn rate(errors: usize, words: usize) -> f64 {
    errors as f64 / words.max(1) as f64
}

/// Behind everything the user does meanwhile.
fn lower_priority() {
    // SAFETY: setpriority has no preconditions; 0 is this process.
    unsafe { libc::setpriority(libc::PRIO_PROCESS, 0, 10) };
}

/// Trains an adapter on every practice sentence, tests it and the standard model on the others,
/// and keeps it if it is better. Says how it goes as JSON events on standard output.
pub fn train(store: &Store, model_dir: &Path) -> i32 {
    let output = Output::default();
    lower_priority();
    let result = output
        .stop_when_asked(Value::to_string)
        .map_err(Problem::from)
        .and_then(|()| train_and_test(store, model_dir, &output));
    end(result, &output, &|event| event.to_string())
}

/// Says why there is no result, if so, and returns the exit status.
fn end(result: Outcome<()>, output: &Output, say: &dyn Fn(&Value) -> String) -> i32 {
    let (event, status) = match result {
        Ok(()) => return DONE,
        Err(Problem::LiveReading) => (
            json!({"event": "stopped", "reason": "live_reading"}),
            STOPPED,
        ),
        Err(Problem::Error(code, message)) => (
            json!({"event": "error", "code": code, "message": message}),
            FAILED,
        ),
    };
    output.line(&say(&event));
    status
}

fn train_and_test(store: &Store, model_dir: &Path, output: &Output) -> Outcome<()> {
    let started = Instant::now();
    let _claim = claim(store)?;
    let class = Class::load(store)?;
    let mut teacher = Teacher::new(model_dir)?;
    let test_mode = is_test_mode();
    let encoder = if test_mode && !model_dir.join(crate::files::ENCODER).exists() {
        String::new()
    } else {
        encoder_digest(model_dir)?
    };
    output.say(&json!({
        "event": "started",
        "protocol": PROTOCOL,
        "pid": std::process::id(),
        "test_mode": test_mode,
        "practice": class.practice.len(),
        "test": class.test.len(),
    }));
    // Each stage's share of the time, roughly.
    let progress = |stage: &str, from: f64, to: f64, done: f64| {
        let done = ((from + (to - from) * done) * 1000.0).round() / 1000.0;
        output.say(&json!({"event": "progress", "stage": stage, "done": done}));
    };
    let standard = teacher.errors(&class.test, None, &mut |done| {
        progress("standard", 0.0, 0.08, done);
    })?;
    let lessons = class.lessons(&class.sentences());
    let trained = teacher.train(&lessons, 1, &mut |done| {
        progress("training", 0.08, 0.92, done);
    })?;
    // Its memory is needed no more.
    teacher.trainer = None;
    let personal = teacher.errors(&class.test, Some(&trained), &mut |done| {
        progress("personal", 0.92, 1.0, done);
    })?;
    let scores = Scores {
        words: class.words(),
        standard,
        personal,
    };
    teacher.give_way()?;
    {
        // From here on it is too late to stop.
        let _held = output.hold();
        store.decide(scores, &encoder, |path| match &trained {
            Trained::Factors(factors) => factors.save(path),
            Trained::Stand(_) => Ok(std::fs::write(path, "test mode")?),
        })?;
    }
    let mut result = result_event(&scores);
    result["event"] = json!("result");
    result["seconds"] = json!(started.elapsed().as_secs_f64().round());
    if !test_mode {
        result["peak_memory_bytes"] = json!(mlx_rs::memory::peak_memory()?);
    }
    output.say(&result);
    Ok(())
}

fn claim(store: &Store) -> Outcome<std::fs::File> {
    store.claim()?.ok_or_else(|| {
        let message = "Another training is running.".to_owned();
        Problem::Error("already_training", message)
    })
}

fn result_event(scores: &Scores) -> Value {
    let reader = |errors| json!({"errors": errors, "rate": rate(errors, scores.words)});
    json!({
        "in_use": if scores.is_personal_better() { "personal" } else { "standard" },
        "words": scores.words,
        "standard": reader(scores.standard),
        "personal": reader(scores.personal),
    })
}

/// What has been recorded, what the last test found, and which reader is in use.
pub fn status(store: &Store, model_dir: &Path) -> Result<Value> {
    let entries = store.entries()?;
    let mut status = match store.scores()? {
        Some(scores) => result_event(&scores),
        None => json!({}),
    };
    // As the service would decide it now.
    let adapter = store.adapter(model_dir).unwrap_or_else(|error| {
        eprintln!("relay-lipread: {error}");
        None
    });
    status["in_use"] = json!(if adapter.is_some() {
        "personal"
    } else {
        "standard"
    });
    let takes = entries
        .iter()
        .map(|take| json!({"take": take.number, "text": take.text, "test": take.test}));
    status["takes"] = json!(takes.collect::<Vec<_>>());
    Ok(status)
}

/// Deletes everything calibration has kept.
pub fn delete(store: &Store) -> Result<()> {
    if store.claim()?.is_none() {
        return Err("a training is running; stop it first".into());
    }
    store.delete()
}

/// Trains on several numbers of the practice sentences and prints a table of how each reads the
/// test sentences. Which reader is in use stays as it is.
pub fn compare(store: &Store, model_dir: &Path) -> i32 {
    let output = Output::default();
    lower_priority();
    let say = |event: &Value| match event["message"].as_str() {
        Some(message) => format!("error: {message}"),
        None => "Stopped: lip reading needs the model. Nothing was changed.".to_owned(),
    };
    let result = output
        .stop_when_asked(|_| "Stopped. Nothing was changed.".to_owned())
        .map_err(Problem::from)
        .and_then(|()| compare_numbers(store, model_dir, &output));
    end(result, &output, &say)
}

fn compare_numbers(store: &Store, model_dir: &Path, output: &Output) -> Outcome<()> {
    let _claim = claim(store)?;
    let class = Class::load(store)?;
    let sentences = class.sentences();
    let most = COMPARED[COMPARED.len() - 1].0;
    if sentences.len() < most {
        let message = format!(
            "{} of the {most} practice sentences are recorded; record the others first.",
            sentences.len()
        );
        return Err(Problem::Error("not_enough_sentences", message));
    }
    let mut teacher = Teacher::new(model_dir)?;
    let words = class.words();
    let trainings: usize = COMPARED.iter().map(|(_, picks)| picks).sum();
    eprintln!(
        "Reading the {} test sentences with the standard model.",
        class.test.len()
    );
    let standard = teacher.errors(&class.test, None, &mut |_| {})?;
    let row = |sentences: &str, pick: &str, errors: f64, seconds: Option<f64>| {
        let share = 100.0 * errors / words.max(1) as f64;
        let time = seconds.map_or("-".to_owned(), |seconds| format!("{seconds:.0} s"));
        let whole = if errors.fract() == 0.0 { 0 } else { 1 };
        let wrong = format!("{errors:.whole$} of {words}");
        format!("{sentences:<10} {pick:<8} {share:>14.1}% {wrong:>12} {time:>14}")
    };
    let mut table = vec![
        format!(
            "{:<10} {:<8} {:>15} {:>12} {:>14}",
            "Sentences", "Pick", "Word error rate", "Words wrong", "Training time"
        ),
        row("standard", "-", standard as f64, None),
    ];
    let mut run = 0;
    for (count, picks) in COMPARED {
        let mut found: Vec<(usize, f64)> = vec![];
        for (pick, chosen) in (1..).zip(choose(&sentences, count, picks)) {
            run += 1;
            eprintln!("Training {run} of {trainings}: {count} sentences, pick {pick}.");
            let started = Instant::now();
            let trained = teacher.train(&class.lessons(&chosen), run as u64, &mut |_| {})?;
            let seconds = started.elapsed().as_secs_f64();
            let errors = teacher.errors(&class.test, Some(&trained), &mut |_| {})?;
            table.push(row(
                &count.to_string(),
                &pick.to_string(),
                errors as f64,
                Some(seconds),
            ));
            found.push((errors, seconds));
        }
        let mean = |sum: f64| sum / picks as f64;
        let errors = mean(found.iter().map(|(errors, _)| *errors as f64).sum());
        let seconds = mean(found.iter().map(|(_, seconds)| seconds).sum());
        table.push(row(&count.to_string(), "average", errors, Some(seconds)));
    }
    output.line(&table.join("\n"));
    Ok(())
}

/// Several choices of `count` sentences, always the same for the same sentences. They have as few
/// in common as there are sentences for: each goes on where the one before ended.
fn choose<'a>(sentences: &[&'a str], count: usize, choices: usize) -> Vec<Vec<&'a str>> {
    let mut shuffled = sentences.to_vec();
    Random(count as u64).shuffle(&mut shuffled);
    let mut endless = shuffled.into_iter().cycle();
    (0..choices)
        .map(|_| endless.by_ref().take(count).collect())
        .collect()
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;

    // What the commands say and store is covered by tests/contract/test_lipread_calibration.py.
    #[test]
    fn choices_differ_and_have_each_sentence_once() {
        let names: Vec<String> = (0..20).map(|i| format!("s{i}")).collect();
        let sentences: Vec<&str> = names.iter().map(String::as_str).collect();
        for (count, choices) in COMPARED {
            let chosen = choose(&sentences, count, choices);
            assert_eq!(chosen, choose(&sentences, count, choices));
            let mut uses: BTreeMap<&str, usize> = BTreeMap::new();
            for choice in &chosen {
                assert_eq!(choice.iter().collect::<HashSet<_>>().len(), count);
                for sentence in choice {
                    *uses.entry(sentence).or_default() += 1;
                }
            }
            // As even as it can be.
            let most = (count * choices).div_ceil(20);
            assert!(uses.values().all(|&uses| uses <= most), "{uses:?}");
        }
    }
}
