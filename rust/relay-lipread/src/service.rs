//! The lip-reading service: camera frames in, text out, over one Unix socket connection. The
//! protocol is docs/specs/lipread-service-protocol.md. How previews and finals are scheduled is
//! ported from `Engine` in Speechless `Engine/live.py` (MIT).
//!
//! One thread reads the connection and finds phrases, one runs the model, one punctuates finished
//! text, one writes. Frames and text stay in memory and are never logged.

use std::collections::{BTreeSet, VecDeque};
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::adapter::Factors;
use crate::align::Crop;
use crate::calibration::Store;
use crate::capture::{Capture, Event, TimedCrop, at_25_fps, clip};
use crate::files::ModelUse;
use crate::wire::{
    End, FRAME, Message, PROTOCOL, REQUEST, accept, finish_writing, frame, is_test_mode, listen,
    micros, milliseconds, read_message, serve_one, spawn, stopped, write_events,
};
use crate::{Model, Precision, Punctuator, Result};

const PREVIEW_BEAM: usize = 4;
const QUICK_BEAM: usize = 4;
/// Also what an adapter is tested at.
pub const FINAL_BEAM: usize = 10;
/// Phrases waiting for their final text. One more gets its preview as final text.
const MAX_WAITING: usize = 3;

/// Turns the crops of a phrase at 25 frames a second into text. It stays on one thread.
trait Reader {
    /// An empty text when `cancelled` says so.
    fn read(
        &self,
        crops: &[Arc<Crop>],
        beam: usize,
        cancelled: &dyn Fn() -> bool,
    ) -> Result<String>;
}

impl Reader for Model {
    fn read(
        &self,
        crops: &[Arc<Crop>],
        beam: usize,
        cancelled: &dyn Fn() -> bool,
    ) -> Result<String> {
        let features = self.encode(&clip(crops))?;
        let tokens = self.decode(&features, beam, cancelled)?;
        Ok(self.text(&tokens.unwrap_or_default()))
    }
}

/// The model's stand-in in test mode. Its text says what it was given.
struct TestReader {
    decode: Duration,
}

impl TestReader {
    fn load() -> Self {
        std::thread::sleep(milliseconds("RELAY_LIPREAD_TEST_LOAD_MS"));
        Self {
            decode: milliseconds("RELAY_LIPREAD_TEST_DECODE_MS"),
        }
    }
}

impl Reader for TestReader {
    fn read(
        &self,
        crops: &[Arc<Crop>],
        beam: usize,
        cancelled: &dyn Fn() -> bool,
    ) -> Result<String> {
        let end = Instant::now() + self.decode;
        while Instant::now() < end {
            if cancelled() {
                return Ok(String::new());
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        let mean = |pixels: fn(&Crop) -> &[u8]| {
            let all = crops.iter().flat_map(|crop| pixels(crop));
            let count = all.clone().count().max(1);
            all.map(|&x| usize::from(x)).sum::<usize>() / count
        };
        let (lip, face) = (mean(|crop| &crop.lip), mean(|crop| &crop.face));
        let frames = crops.len();
        Ok(format!("frames {frames} lip {lip} face {face} beam {beam}"))
    }
}

/// Punctuates a text. It stays on one thread.
trait Formatter {
    fn format(&mut self, text: &str) -> Result<String>;
}

impl Formatter for Punctuator {
    fn format(&mut self, text: &str) -> Result<String> {
        Punctuator::format(self, text)
    }
}

/// `None` when the model is not installed.
type Loaded = Result<Option<Box<dyn Formatter>>>;

/// The punctuation model's stand-in in test mode. Its text says how often it was loaded.
struct TestFormatter {
    loads: u32,
}

impl Formatter for TestFormatter {
    fn format(&mut self, text: &str) -> Result<String> {
        Ok(format!("load {} text {text}", self.loads))
    }
}

/// Work for the punctuation model.
enum Punctuation {
    Warm,
    Release,
    Format { id: u64, text: String },
}

/// Does the requests about punctuation in their order, for as long as the process lives. The
/// model is loaded for the first that needs it. Without it, or when it fails, a text comes back
/// as it was.
fn punctuate(
    requests: &Receiver<Punctuation>,
    out: &Sender<Option<Value>>,
    mut load: impl FnMut() -> Loaded,
) {
    let mut formatter = None;
    for request in requests {
        if let Punctuation::Release = request {
            formatter = None;
            continue;
        }
        if formatter.is_none() {
            formatter = load().unwrap_or_else(|error| {
                eprintln!("relay-lipread: loading the punctuation model failed: {error}");
                None
            });
        }
        let mut format = |text: &str| {
            let formatted = formatter.as_mut()?.format(text);
            formatted
                .inspect_err(|error| eprintln!("relay-lipread: punctuating failed: {error}"))
                .ok()
        };
        if let Punctuation::Format { id, text } = request {
            let text = format(&text).unwrap_or(text);
            let _ = out.send(Some(json!({"event": "formatted", "id": id, "text": text})));
        } else {
            // The first inference is slower than the others.
            format("hello");
        }
    }
}

/// Work for the model that must not be lost.
enum Job {
    Final {
        id: u64,
        crops: Vec<TimedCrop>,
        draft: String,
        beam: usize,
    },
    /// The answer to `finish_now`, due when every phrase before it has its text.
    Boundary { id: u64 },
}

/// What the threads share. Events are sent while it is locked, so they leave in the order in
/// which things happened.
struct State {
    /// The phrase in progress and its last preview.
    live: Option<u64>,
    draft: String,
    /// Phrases that have ended and have no final text yet.
    pending: BTreeSet<u64>,
    /// Only the newest preview is worth reading.
    preview: Option<(u64, Vec<TimedCrop>)>,
    jobs: VecDeque<Job>,
    out: Sender<Option<Value>>,
}

impl State {
    fn emit(&self, event: Value) {
        // Without a writer the connection is gone, and so soon is the process.
        let _ = self.out.send(Some(event));
    }

    fn complete(&mut self, id: u64, text: &str) {
        if self.pending.remove(&id) {
            self.emit(json!({"event": "final", "id": id, "text": text}));
        }
    }
}

struct Engine {
    state: Mutex<State>,
    work: Condvar,
}

impl Engine {
    fn new(out: Sender<Option<Value>>) -> Self {
        Self {
            state: Mutex::new(State {
                live: None,
                draft: String::new(),
                pending: BTreeSet::new(),
                preview: None,
                jobs: VecDeque::new(),
                out,
            }),
            work: Condvar::new(),
        }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().expect("no thread panics with the state")
    }

    fn error(&self, id: u64, code: &str, message: &str) {
        self.lock()
            .emit(json!({"event": "error", "id": id, "code": code, "message": message}));
    }

    /// Passes on what the frames led to. A phrase that ends here gets its final text at `beam`.
    fn take(&self, events: Vec<Event>, beam: usize) {
        for event in events {
            let mut state = self.lock();
            match event {
                Event::Started { id } => state.live = Some(id),
                Event::Preview { id, crops } => state.preview = Some((id, crops)),
                Event::Ended {
                    id,
                    crops,
                    readable,
                } => {
                    state.live = None;
                    state.preview = None;
                    state.pending.insert(id);
                    let draft = std::mem::take(&mut state.draft);
                    let mut pending = json!({"event": "pending", "id": id, "text": draft});
                    add_span(&mut pending, &crops);
                    state.emit(pending);
                    let is_final = |job: &&Job| matches!(job, Job::Final { .. });
                    let waiting = state.jobs.iter().filter(is_final).count();
                    if !readable {
                        state.complete(id, "");
                    } else if beam == FINAL_BEAM && waiting >= MAX_WAITING {
                        state.complete(id, &draft);
                    } else {
                        state.jobs.push_back(Job::Final {
                            id,
                            crops,
                            draft,
                            beam,
                        });
                    }
                }
                Event::Face {
                    id,
                    start,
                    found,
                    motion,
                } => {
                    let mut face = json!({
                        "event": "face",
                        "id": id.unwrap_or(0),
                        "found": found,
                        "active": id.is_some(),
                        "motion": motion,
                    });
                    if let Some(start) = start {
                        face["start"] = json!(micros(start));
                    }
                    state.emit(face);
                }
            }
            self.work.notify_one();
        }
    }

    /// Answers `finish_now` once every phrase has its final text, which may be now.
    fn boundary_after_finals(&self, id: u64) {
        let mut state = self.lock();
        if state.pending.is_empty() {
            state.emit(boundary(id, "finish_now"));
        } else {
            state.jobs.push_back(Job::Boundary { id });
            self.work.notify_one();
        }
    }

    /// Drops every phrase, so that nothing more is said about one after `reset`.
    fn reset(&self, id: u64) {
        let mut state = self.lock();
        state.live = None;
        state.draft.clear();
        state.pending.clear();
        state.preview = None;
        state.jobs.clear();
        state.emit(json!({"event": "reset", "id": id}));
        state.emit(json!({
            "event": "face", "id": 0, "found": false, "active": false, "motion": 0.0,
        }));
    }

    /// Reads phrases for as long as the process lives. Finals go before previews.
    fn run(&self, reader: &dyn Reader) {
        loop {
            let mut state = self.lock();
            let job = loop {
                if let Some(job) = state.jobs.pop_front() {
                    break Some(job);
                }
                if state.preview.is_some() {
                    break None;
                }
                state = self
                    .work
                    .wait(state)
                    .expect("no thread panics with the state");
            };
            match job {
                Some(Job::Boundary { id }) => state.emit(boundary(id, "finish_now")),
                Some(Job::Final {
                    id,
                    crops,
                    draft,
                    beam,
                }) => {
                    drop(state);
                    self.read_final(reader, id, &crops, &draft, beam);
                }
                None => {
                    let preview = state.preview.take();
                    drop(state);
                    if let Some((id, crops)) = preview {
                        self.read_preview(reader, id, &crops);
                    }
                }
            }
        }
    }

    fn read_final(
        &self,
        reader: &dyn Reader,
        id: u64,
        crops: &[TimedCrop],
        draft: &str,
        beam: usize,
    ) {
        let cancelled = || !self.lock().pending.contains(&id);
        if cancelled() {
            return;
        }
        let read = reader.read(&at_25_fps(crops), beam, &cancelled);
        let mut state = self.lock();
        if !state.pending.contains(&id) {
            return;
        }
        let text = read.unwrap_or_else(|error| {
            eprintln!("relay-lipread: reading a phrase failed: {error}");
            state.emit(json!({
                "event": "error",
                "id": id,
                "code": "decode_failed",
                "message": "The phrase could not be read; its final text is the last preview.",
            }));
            String::new()
        });
        state.complete(id, if text.is_empty() { draft } else { &text });
    }

    fn read_preview(&self, reader: &dyn Reader, id: u64, crops: &[TimedCrop]) {
        let stale = |state: &State| state.live != Some(id);
        if stale(&self.lock()) {
            return;
        }
        match reader.read(&at_25_fps(crops), PREVIEW_BEAM, &|| stale(&self.lock())) {
            Ok(text) => {
                let mut state = self.lock();
                if !stale(&state) && !text.is_empty() && text != state.draft {
                    let mut partial = json!({"event": "partial", "id": id, "text": text});
                    add_span(&mut partial, crops);
                    state.emit(partial);
                    state.draft = text;
                }
            }
            Err(error) => eprintln!("relay-lipread: reading a preview failed: {error}"),
        }
    }
}

/// When the phrase's first and last frame so far were captured, in the client's microseconds.
fn add_span(event: &mut Value, crops: &[TimedCrop]) {
    if let (Some(first), Some(last)) = (crops.first(), crops.last()) {
        event["start"] = json!(micros(first.0));
        event["end"] = json!(micros(last.0));
    }
}

fn boundary(id: u64, op: &str) -> Value {
    json!({"event": "boundary", "id": id, "op": op})
}

/// Reads the client's messages until the connection ends.
fn intake(mut connection: impl Read, engine: &Engine, punctuation: &Sender<Punctuation>) -> End {
    let mut capture = Capture::default();
    let mut message = vec![];
    // The receiver lives as long as the process.
    let ask = |request| drop(punctuation.send(request));
    loop {
        let read = read_message(&mut connection, &mut message);
        let current = capture.current().unwrap_or(0);
        let kind = match read {
            Message::Read(kind) => kind,
            Message::Closed => return End::Normal,
            Message::TooLarge(text) => {
                engine.error(current, "message_too_large", &text);
                return End::Broken;
            }
        };
        match kind {
            FRAME => match frame(&message) {
                Ok((now, image, face)) => {
                    engine.take(capture.frame(now, image, face.as_ref()), FINAL_BEAM);
                }
                Err(error) => engine.error(current, "invalid_frame", error),
            },
            REQUEST => {
                let request: Option<Value> = serde_json::from_slice(&message).ok();
                match request.as_ref().and_then(|request| request["op"].as_str()) {
                    Some("end_phrase") => {
                        let at = request.as_ref().and_then(|request| request["at"].as_u64());
                        let before = capture.current();
                        let events = match at {
                            Some(at) => capture.split(at as f64 * 1e-6),
                            None => capture.finish(),
                        };
                        // Cut in the past, the phrase that ended is not the newest one.
                        let split = at.is_some() && !events.is_empty();
                        let ended = before.filter(|_| split).unwrap_or(capture.last_id());
                        engine.take(events, FINAL_BEAM);
                        engine.lock().emit(boundary(ended, "end_phrase"));
                    }
                    Some("finish_now") => {
                        engine.take(capture.finish(), QUICK_BEAM);
                        engine.boundary_after_finals(capture.last_id());
                    }
                    Some("reset") => {
                        capture.clear();
                        engine.reset(capture.last_id());
                    }
                    Some("format") => match format_request(request.as_ref()) {
                        Some(request) => ask(request),
                        None => {
                            let text = "A format request needs a whole number as id and a text.";
                            engine.error(current, "invalid_request", text);
                        }
                    },
                    Some("warm_punctuation") => ask(Punctuation::Warm),
                    Some("release_punctuation") => ask(Punctuation::Release),
                    Some("shutdown") => return End::Normal,
                    Some(_) => engine.error(current, "unknown_op", "Unknown op."),
                    None => {
                        let text = "A request must be a JSON object with an op.";
                        engine.error(current, "invalid_request", text);
                    }
                }
            }
            _ => engine.error(current, "unknown_message", "Unknown message type."),
        }
    }
}

fn format_request(request: Option<&Value>) -> Option<Punctuation> {
    let request = request?;
    Some(Punctuation::Format {
        id: request["id"].as_u64()?,
        text: request["text"].as_str()?.to_owned(),
    })
}

/// The personal adapter to read with. Without a usable one the standard model reads, and why is
/// noted when there should have been one.
fn personal(calibration: &Store, model_dir: &Path) -> Option<PathBuf> {
    calibration.adapter(model_dir).unwrap_or_else(|error| {
        eprintln!("relay-lipread: reading with the standard model: {error}");
        None
    })
}

/// The model, and whether it reads with the personal adapter.
fn load_model(model_dir: &Path, calibration: &Store) -> Result<(Model, bool)> {
    let mut model = Model::load(model_dir, Precision::Half)?;
    let Some(adapter) = personal(calibration, model_dir) else {
        return Ok((model, false));
    };
    match Factors::load(&adapter).and_then(|factors| model.personalize(&factors)) {
        Ok(()) => Ok((model, true)),
        Err(error) => {
            eprintln!("relay-lipread: reading with the standard model: {error}");
            // Some of its layers may have been changed.
            Ok((Model::load(model_dir, Precision::Half)?, false))
        }
    }
}

/// Loads the model, reports `ready` and reads phrases. Returns only when the model cannot be
/// loaded.
fn run_model(engine: &Engine, model_dir: &Path, calibration: &Store, test_mode: bool) {
    // Held for as long as the process reads.
    let _in_use = match ModelUse::live(model_dir) {
        Ok(in_use) => Some(in_use),
        Err(error) => {
            eprintln!("relay-lipread: sharing the model with training failed: {error}");
            None
        }
    };
    let load = || -> Result<(Box<dyn Reader>, bool)> {
        if test_mode {
            let reader = Box::new(TestReader::load());
            return Ok((reader, personal(calibration, model_dir).is_some()));
        }
        let (model, personal) = load_model(model_dir, calibration)?;
        model.warm_up()?;
        Ok((Box::new(model), personal))
    };
    match load() {
        Ok((reader, personal)) => {
            let mut ready = json!({
                "event": "ready",
                "id": 0,
                "protocol": PROTOCOL,
                "pid": std::process::id(),
                "test_mode": test_mode,
            });
            if personal {
                ready["personal"] = json!(true);
            }
            engine.lock().emit(ready);
            engine.run(&*reader);
        }
        Err(error) => {
            eprintln!("relay-lipread: {error}");
            engine.error(0, "model_unavailable", &error.to_string());
        }
    }
}

/// Serves one client and ends the process. `calibration` may hold a personal adapter.
pub fn serve(socket: &Path, model_dir: PathBuf, calibration: Store) -> ! {
    serve_one(socket, |parent| {
        serve_client(socket, model_dir, calibration, parent)
    })
}

fn serve_client(
    socket: &Path,
    model_dir: PathBuf,
    calibration: Store,
    parent: i32,
) -> std::io::Result<i32> {
    let listener = listen(socket)?;
    let test_mode = is_test_mode();
    let (out, events) = channel();
    let engine = Arc::new(Engine::new(out.clone()));
    let (punctuation, requests) = channel();
    {
        let (out, model_dir) = (out.clone(), model_dir.clone());
        let mut loads = 0;
        let load = move || -> Loaded {
            if test_mode {
                loads += 1;
                return Ok(Some(Box::new(TestFormatter { loads })));
            }
            if !Punctuator::is_installed(&model_dir) {
                return Ok(None);
            }
            Ok(Some(Box::new(Punctuator::load(&model_dir)?)))
        };
        spawn("punctuation", move || punctuate(&requests, &out, load))?;
    }
    let model = {
        let engine = engine.clone();
        spawn("model", move || {
            run_model(&engine, &model_dir, &calibration, test_mode);
        })?
    };
    let Some(connection) = accept(listener, socket, parent)? else {
        return Ok(0);
    };
    let writer = {
        let connection = connection.try_clone()?;
        spawn("write", move || write_events(connection, &events))?
    };
    let intake = {
        let engine = engine.clone();
        let connection = BufReader::with_capacity(1 << 16, connection);
        spawn("frames", move || intake(connection, &engine, &punctuation))?
    };
    let status = loop {
        if stopped(parent) {
            break 0;
        }
        if intake.is_finished() {
            break i32::from(!matches!(intake.join(), Ok(End::Normal)));
        }
        if model.is_finished() {
            if model.join().is_err() {
                engine.error(0, "internal_error", "The reader stopped.");
            }
            break 1;
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    finish_writing(&out, &writer);
    Ok(status)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Broken;

    impl Reader for Broken {
        fn read(&self, _: &[Arc<Crop>], _: usize, _: &dyn Fn() -> bool) -> Result<String> {
            Err("no".into())
        }
    }

    // The rest of the service is covered by tests/contract/test_lipread_contract.py.
    #[test]
    fn a_phrase_that_cannot_be_read_ends_with_its_preview() {
        let (out, events) = channel();
        let engine = Engine::new(out);
        engine.lock().draft = "so far".to_owned();
        engine.lock().live = Some(7);
        engine.take(
            vec![Event::Ended {
                id: 7,
                crops: vec![],
                readable: true,
            }],
            FINAL_BEAM,
        );
        let Some(Job::Final {
            id,
            crops,
            draft,
            beam,
        }) = engine.lock().jobs.pop_front()
        else {
            panic!("no phrase to read");
        };
        engine.read_final(&Broken, id, &crops, &draft, beam);
        let told: Vec<Value> = events.try_iter().flatten().collect();
        assert_eq!(told.len(), 3);
        assert_eq!(
            told[0],
            json!({"event": "pending", "id": 7, "text": "so far"})
        );
        assert_eq!(
            (&told[1]["code"], &told[1]["id"]),
            (&json!("decode_failed"), &json!(7))
        );
        assert_eq!(
            told[2],
            json!({"event": "final", "id": 7, "text": "so far"})
        );
    }

    #[test]
    fn a_text_that_cannot_be_punctuated_comes_back_as_it_was() {
        struct BrokenFormatter;
        impl Formatter for BrokenFormatter {
            fn format(&mut self, _: &str) -> Result<String> {
                Err("no".into())
            }
        }
        let loads: [fn() -> Loaded; 3] = [
            // Not installed, unusable, and failing at the text.
            || Ok(None),
            || Err("no".into()),
            || Ok(Some(Box::new(BrokenFormatter))),
        ];
        for load in loads {
            let (out, events) = channel();
            let (requests, queue) = channel();
            requests.send(Punctuation::Warm).unwrap();
            let text = "as it was".to_owned();
            requests.send(Punctuation::Format { id: 3, text }).unwrap();
            drop(requests);
            punctuate(&queue, &out, load);
            let told: Vec<Value> = events.try_iter().flatten().collect();
            assert_eq!(
                told,
                [json!({"event": "formatted", "id": 3, "text": "as it was"})]
            );
        }
    }
}
