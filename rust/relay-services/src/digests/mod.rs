//! Digests (RR-625): the personal library of two-host audio digests and the
//! background job that makes each one.
//!
//! The library lives in `<state root>/digests`, beside the global notes
//! library, one folder per digest:
//!
//! - `digest.md`: front matter (one `key: <JSON value>` per line) with the
//!   id, title, source kind and URL or file name, dates, status, progress,
//!   error code and message, duration and whether the source was cut; the
//!   body is the summary.
//! - `source.txt`: the extracted text, at most [`SOURCE_CHAR_LIMIT`]
//!   characters.
//! - `script.json`: the dialogue ([`script`]).
//! - `audio.m4a` and `timings.json`: the recording ([`render`]).
//!
//! The daemon owns every read and write. A job goes `extracted →
//! writing_script → recording → ready`, or `failed` with an error code and a
//! short message. Each step skips itself when its output exists, so a retry
//! resumes where the job stopped, and a job a daemon restart interrupted is
//! queued again on start. One worker thread runs the jobs in order, so at
//! most one render runs at a time.

pub mod chat;
pub mod render;
pub mod script;

use std::collections::VecDeque;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use relay_intents::json::{self, Dict, Value};

use crate::notes::util;
use crate::{Error, Result};
use render::Render;
use script::{Script, ScriptProvider, Source};

/// The longest source kept, in characters; the rest is cut.
pub const SOURCE_CHAR_LIMIT: usize = 100_000;
pub const SOURCE_KINDS: [&str; 3] = ["url", "text", "file"];
const CUT_NOTICE: &str =
    "The source was cut to its first 100,000 characters before this digest was written.";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Extracted,
    WritingScript,
    Recording,
    Ready,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Extracted => "extracted",
            Status::WritingScript => "writing_script",
            Status::Recording => "recording",
            Status::Ready => "ready",
            Status::Failed => "failed",
        }
    }

    fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "extracted" => Status::Extracted,
            "writing_script" => Status::WritingScript,
            "recording" => Status::Recording,
            "ready" => Status::Ready,
            "failed" => Status::Failed,
            _ => return None,
        })
    }

    /// Still to finish: queued again when the daemon starts.
    pub fn in_progress(self) -> bool {
        matches!(
            self,
            Status::Extracted | Status::WritingScript | Status::Recording
        )
    }
}

/// `digest.md`.
#[derive(Clone, Debug, PartialEq)]
pub struct Digest {
    pub id: String,
    /// The caller's title hint until the script names the digest.
    pub title: String,
    pub source_kind: String,
    pub source_url: Option<String>,
    pub file_name: Option<String>,
    pub created_at: String,
    pub updated_at: String,
    pub status: Status,
    /// "Writing the script" or "Recording 7 of 18" while a step runs.
    pub progress: Option<String>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
    /// Seconds of audio, once recorded.
    pub duration: Option<f64>,
    pub source_truncated: bool,
    pub summary: String,
}

fn optional_text(value: Option<String>) -> Value {
    value.map_or(Value::Null, Value::Str)
}

impl Digest {
    fn fields(&self) -> Dict {
        let mut fields = Dict::new();
        fields.insert("id", self.id.as_str());
        fields.insert("title", self.title.as_str());
        fields.insert("source_kind", self.source_kind.as_str());
        fields.insert("source_url", optional_text(self.source_url.clone()));
        fields.insert("file_name", optional_text(self.file_name.clone()));
        fields.insert("created_at", self.created_at.as_str());
        fields.insert("updated_at", self.updated_at.as_str());
        fields.insert("status", self.status.as_str());
        fields.insert("progress", optional_text(self.progress.clone()));
        fields.insert("error_code", optional_text(self.error_code.clone()));
        fields.insert("error_message", optional_text(self.error_message.clone()));
        fields.insert("duration", self.duration.map_or(Value::Null, Value::Float));
        fields.insert("source_truncated", self.source_truncated);
        fields
    }

    /// The Markdown file.
    pub fn render(&self) -> String {
        let mut text = String::from("---\n");
        for (key, value) in self.fields().iter() {
            text.push_str(&format!("{key}: {}\n", json::dumps_unicode(value)));
        }
        text.push_str("---\n");
        if !self.summary.is_empty() {
            text.push('\n');
            text.push_str(&self.summary);
            text.push('\n');
        }
        if self.source_truncated {
            text.push('\n');
            text.push_str(CUT_NOTICE);
            text.push('\n');
        }
        text
    }

    /// Reads `digest.md` back.
    pub fn parse(text: &str) -> Option<Self> {
        let rest = text.strip_prefix("---\n")?;
        let (front, body) = rest.split_once("\n---\n")?;
        let mut fields = Dict::new();
        for line in front.lines() {
            let (key, value) = line.split_once(": ")?;
            fields.insert(key, json::parse(value)?);
        }
        let text = |key: &str| fields.get(key).and_then(Value::as_str).map(str::to_string);
        let source_truncated = fields.get("source_truncated").is_some_and(Value::truthy);
        let mut summary = body.trim();
        if source_truncated {
            summary = summary.strip_suffix(CUT_NOTICE).unwrap_or(summary).trim();
        }
        Some(Self {
            id: text("id")?,
            title: text("title").unwrap_or_default(),
            source_kind: text("source_kind")?,
            source_url: text("source_url"),
            file_name: text("file_name"),
            created_at: text("created_at")?,
            updated_at: text("updated_at").unwrap_or_default(),
            status: Status::parse(&text("status")?)?,
            progress: text("progress"),
            error_code: text("error_code"),
            error_message: text("error_message"),
            duration: fields.get("duration").and_then(Value::py_float),
            source_truncated,
            summary: summary.to_string(),
        })
    }
}

/// A create request.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct NewDigest {
    pub title: String,
    pub source_kind: String,
    pub source_url: String,
    pub file_name: String,
    pub text: String,
}

fn not_found(id: &str) -> Error {
    Error::new(
        "ArtifactValidationError",
        format!("no digest matches {id:?}"),
    )
}

/// `digest-` and 32 lower-case hex digits; anything else is refused before
/// it reaches a path.
fn checked_id(id: &str) -> Result<&str> {
    let hex = id.strip_prefix("digest-").unwrap_or("");
    if hex.len() == 32
        && hex
            .chars()
            .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c))
    {
        Ok(id)
    } else {
        Err(Error::value(format!("invalid digest ID: {id:?}")))
    }
}

/// Writes through a temporary file and a rename.
fn write_atomic(path: &Path, content: &[u8]) -> Result<()> {
    let partial = path.with_extension("partial");
    fs::write(&partial, content)?;
    fs::rename(&partial, path)?;
    Ok(())
}

/// The first `limit` characters, cut back to a space when one is near.
fn cut_text(text: &str, limit: usize) -> (String, bool) {
    let Some((end, _)) = text.char_indices().nth(limit) else {
        return (text.to_string(), false);
    };
    let head = &text[..end];
    let floor = head.len().saturating_sub(200);
    let end = head
        .rfind(char::is_whitespace)
        .filter(|space| *space >= floor)
        .unwrap_or(head.len());
    (head[..end].trim_end().to_string(), true)
}

/// The folders and files. One lock orders every write, so a job's update
/// never recreates a digest a delete removed.
pub struct DigestLibrary {
    root: PathBuf,
    lock: Mutex<()>,
}

impl DigestLibrary {
    pub fn new(root: &Path) -> Self {
        Self {
            root: root.to_path_buf(),
            lock: Mutex::new(()),
        }
    }

    fn guard(&self) -> MutexGuard<'_, ()> {
        self.lock
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn folder(&self, id: &str) -> PathBuf {
        self.root.join(id)
    }

    /// Checks the request, cuts the source and writes `source.txt` and
    /// `digest.md` as `extracted`.
    pub fn create(&self, request: &NewDigest) -> Result<Digest> {
        let kind = request.source_kind.trim();
        if !SOURCE_KINDS.contains(&kind) {
            return Err(Error::value("source_kind must be url, text or file"));
        }
        let source_url = request.source_url.trim();
        let file_name = request.file_name.trim();
        if kind == "url"
            && !(source_url.starts_with("https://") || source_url.starts_with("http://"))
        {
            return Err(Error::value(
                "a url digest needs an http or https source_url",
            ));
        }
        if kind == "file" && file_name.is_empty() {
            return Err(Error::value("a file digest needs its file_name"));
        }
        let text = request.text.trim();
        if !text.chars().any(char::is_alphanumeric) {
            return Err(Error::value("the extracted text is empty"));
        }
        let (text, source_truncated) = cut_text(text, SOURCE_CHAR_LIMIT);
        let now = util::utc_now_isoformat();
        let digest = Digest {
            id: format!("digest-{}", util::uuid4_hex()),
            title: request
                .title
                .lines()
                .next()
                .unwrap_or("")
                .trim()
                .chars()
                .take(200)
                .collect(),
            source_kind: kind.to_string(),
            source_url: (kind == "url").then(|| source_url.to_string()),
            file_name: (kind == "file").then(|| file_name.to_string()),
            created_at: now.clone(),
            updated_at: now,
            status: Status::Extracted,
            progress: None,
            error_code: None,
            error_message: None,
            duration: None,
            source_truncated,
            summary: String::new(),
        };
        let _guard = self.guard();
        let folder = self.folder(&digest.id);
        fs::create_dir_all(&folder)?;
        write_atomic(&folder.join("source.txt"), text.as_bytes())?;
        write_atomic(&folder.join("digest.md"), digest.render().as_bytes())?;
        Ok(digest)
    }

    fn read(&self, id: &str) -> Result<Digest> {
        let text = match fs::read_to_string(self.folder(checked_id(id)?).join("digest.md")) {
            Ok(text) => text,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Err(not_found(id));
            }
            Err(error) => return Err(error.into()),
        };
        Digest::parse(&text).ok_or_else(|| Error::runtime(format!("digest {id} is unreadable")))
    }

    pub fn get(&self, id: &str) -> Result<Digest> {
        let _guard = self.guard();
        self.read(id)
    }

    /// Every readable digest, newest first.
    pub fn list(&self) -> Result<Vec<Digest>> {
        let _guard = self.guard();
        let entries = match fs::read_dir(&self.root) {
            Ok(entries) => entries,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(error.into()),
        };
        let mut digests: Vec<Digest> = entries
            .flatten()
            .filter_map(|entry| entry.file_name().to_str().map(str::to_string))
            .filter(|name| checked_id(name).is_ok())
            .filter_map(|name| self.read(&name).ok())
            .collect();
        digests.sort_by(|a, b| b.created_at.cmp(&a.created_at).then(b.id.cmp(&a.id)));
        Ok(digests)
    }

    /// Changes `digest.md`; `None` when the digest is gone.
    pub fn update(&self, id: &str, change: impl FnOnce(&mut Digest)) -> Result<Option<Digest>> {
        let _guard = self.guard();
        let mut digest = match self.read(id) {
            Ok(digest) => digest,
            Err(error) if error.class == "ArtifactValidationError" => return Ok(None),
            Err(error) => return Err(error),
        };
        change(&mut digest);
        digest.updated_at = util::utc_now_isoformat();
        write_atomic(
            &self.folder(id).join("digest.md"),
            digest.render().as_bytes(),
        )?;
        Ok(Some(digest))
    }

    pub fn delete(&self, id: &str) -> Result<()> {
        let _guard = self.guard();
        self.read(id)?;
        fs::remove_dir_all(self.folder(id))?;
        Ok(())
    }

    /// Writes a file into a digest that still exists.
    fn write_file(&self, id: &str, name: &str, content: &[u8]) -> Result<bool> {
        let _guard = self.guard();
        let folder = self.folder(checked_id(id)?);
        if !folder.join("digest.md").exists() {
            return Ok(false);
        }
        write_atomic(&folder.join(name), content)?;
        Ok(true)
    }

    /// `script.json`, when it is there and well formed.
    pub fn script(&self, id: &str) -> Option<Script> {
        let text = fs::read_to_string(self.folder(id).join("script.json")).ok()?;
        Script::from_value(&json::parse(&text)?).ok()
    }

    /// `source.txt`, when it is there.
    pub fn source(&self, id: &str) -> Option<String> {
        fs::read_to_string(self.folder(checked_id(id).ok()?).join("source.txt")).ok()
    }

    fn timings(&self, id: &str) -> Option<Value> {
        json::parse(&fs::read_to_string(self.folder(id).join("timings.json")).ok()?)
    }

    fn recorded(&self, id: &str) -> bool {
        let folder = self.folder(id);
        folder.join("audio.m4a").is_file() && folder.join("timings.json").is_file()
    }

    /// A digest as the routes answer it; `detail` adds the script, timings
    /// and the audio file's path.
    pub fn card(&self, digest: &Digest, detail: bool) -> Dict {
        let mut card = digest.fields();
        card.insert("summary", digest.summary.as_str());
        let folder = self.folder(&digest.id);
        let mut files = Dict::new();
        for name in [
            "digest.md",
            "source.txt",
            "script.json",
            "audio.m4a",
            "timings.json",
        ] {
            files.insert(name, folder.join(name).is_file());
        }
        card.insert("files", files);
        if detail {
            card.insert("folder", folder.to_string_lossy().into_owned());
            card.insert(
                "audio_path",
                if digest.status == Status::Ready {
                    Value::Str(folder.join("audio.m4a").to_string_lossy().into_owned())
                } else {
                    Value::Null
                },
            );
            card.insert(
                "script",
                self.script(&digest.id)
                    .map_or(Value::Null, |script| script.to_value()),
            );
            card.insert("timings", self.timings(&digest.id).unwrap_or(Value::Null));
        }
        card
    }
}

/// The short message a failed digest shows for its error code.
pub fn error_message(code: &str) -> &'static str {
    match code {
        "subscription_unverified" => {
            "Claude is not signed in with a subscription. Sign in inside Relay Runner (claude auth login), then retry."
        }
        "cli_unavailable" => "The Claude CLI is not available. Install it, then retry.",
        "script_timeout" => "Writing the script took too long and was stopped. Retry to try again.",
        "script_invalid" => {
            "The script did not meet the digest rules after three tries. Retry to write it again."
        }
        "render_unavailable" => {
            "The recorder is missing from this Relay Runner install. Reinstall Relay Runner, then retry."
        }
        "voices_unavailable" => {
            "The Kokoro voices are not installed yet. Open Relay Runner to finish setup, then retry."
        }
        "render_timeout" => "Recording took too long and was stopped. Retry to record it again.",
        "render_failed" => "Recording the audio failed. Retry to record it again.",
        "storage_error" => "The digest's files could not be saved. Retry when there is disk space.",
        _ => {
            "Claude could not write the script. If it is not signed in, sign in with your subscription inside Relay Runner (claude auth login), then retry."
        }
    }
}

/// The error code a failed step records.
fn error_code(step: Status, error: &Error) -> String {
    match (error.class, error.message.as_str()) {
        (script::SCRIPT_INVALID, _) => "script_invalid".into(),
        ("GenerationError", "timeout") => "script_timeout".into(),
        ("GenerationError" | "RenderError", code) => code.into(),
        ("OSError", _) => "storage_error".into(),
        _ if step == Status::Recording => "render_failed".into(),
        _ => "provider_error".into(),
    }
}

#[derive(Default)]
struct JobState {
    queue: VecDeque<String>,
    /// The running job and its cancel flag.
    active: Option<(String, Arc<AtomicBool>)>,
    thread: Option<JoinHandle<()>>,
}

struct Shared {
    library: DigestLibrary,
    writer: Arc<dyn ScriptProvider>,
    renderer: Arc<dyn Render>,
    state: Mutex<JobState>,
    condition: Condvar,
    shutdown: AtomicBool,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, JobState> {
        self.state
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }
}

/// The library and its job queue, as the routes use them.
#[derive(Clone)]
pub struct Digests {
    shared: Arc<Shared>,
}

impl Digests {
    pub fn new(root: &Path, writer: Arc<dyn ScriptProvider>, renderer: Arc<dyn Render>) -> Self {
        Self {
            shared: Arc::new(Shared {
                library: DigestLibrary::new(root),
                writer,
                renderer,
                state: Mutex::new(JobState::default()),
                condition: Condvar::new(),
                shutdown: AtomicBool::new(false),
            }),
        }
    }

    pub fn library(&self) -> &DigestLibrary {
        &self.shared.library
    }

    /// `POST /v1/artifacts/digests/create`.
    pub fn create(&self, request: &NewDigest) -> Result<Dict> {
        let digest = self.shared.library.create(request)?;
        self.schedule(&digest.id);
        Ok(self.single(&digest))
    }

    /// `GET /v1/artifacts/digests`.
    pub fn list(&self) -> Result<Dict> {
        let digests = self.shared.library.list()?;
        let cards: Vec<Value> = digests
            .iter()
            .map(|digest| Value::Dict(self.shared.library.card(digest, false)))
            .collect();
        let mut body = Dict::new();
        body.insert("total_count", cards.len() as i64);
        body.insert("digests", cards);
        Ok(body)
    }

    /// `GET /v1/artifacts/digests/{id}`.
    pub fn get(&self, id: &str) -> Result<Dict> {
        let digest = self.shared.library.get(id)?;
        Ok(self.single(&digest))
    }

    /// `POST /v1/artifacts/digests/{id}/delete`: stops its job first.
    pub fn delete(&self, id: &str) -> Result<Dict> {
        checked_id(id)?;
        {
            let mut state = self.shared.state();
            state.queue.retain(|queued| queued != id);
            if let Some((active, cancel)) = &state.active
                && active == id
            {
                cancel.store(true, Ordering::SeqCst);
            }
        }
        self.shared.library.delete(id)?;
        let mut body = Dict::new();
        body.insert("id", id);
        body.insert("deleted", true);
        Ok(body)
    }

    /// `POST /v1/artifacts/digests/{id}/retry`: a failed digest goes back to
    /// the queue and resumes at the step that failed.
    pub fn retry(&self, id: &str) -> Result<Dict> {
        let current = self.shared.library.get(id)?;
        if current.status != Status::Failed {
            if current.status.in_progress() {
                self.schedule(id);
                return Ok(self.single(&current));
            }
            return Err(Error::value("only a failed digest can be retried"));
        }
        let digest = self
            .shared
            .library
            .update(id, |digest| {
                digest.status = Status::Extracted;
                digest.progress = None;
                digest.error_code = None;
                digest.error_message = None;
            })?
            .ok_or_else(|| not_found(id))?;
        self.schedule(id);
        Ok(self.single(&digest))
    }

    fn single(&self, digest: &Digest) -> Dict {
        let mut body = Dict::new();
        body.insert("digest", self.shared.library.card(digest, true));
        body
    }

    /// Queues every digest a previous daemon left unfinished; returns how
    /// many.
    pub fn recover(&self) -> usize {
        let Ok(digests) = self.shared.library.list() else {
            return 0;
        };
        let mut unfinished: Vec<&Digest> = digests
            .iter()
            .filter(|digest| digest.status.in_progress())
            .collect();
        // Oldest first, as they were queued.
        unfinished.reverse();
        for digest in &unfinished {
            self.schedule(&digest.id);
        }
        unfinished.len()
    }

    /// Adds a digest to the queue once, starting the worker when needed.
    pub fn schedule(&self, id: &str) -> bool {
        let shared = &self.shared;
        let mut state = shared.state();
        if shared.shutdown.load(Ordering::SeqCst) {
            return false;
        }
        let running = state
            .active
            .as_ref()
            .is_some_and(|(active, _)| active == id);
        if !running && !state.queue.iter().any(|queued| queued == id) {
            state.queue.push_back(id.to_string());
        }
        if state.thread.is_none() {
            let worker = shared.clone();
            state.thread = Some(
                thread::Builder::new()
                    .name("digests".into())
                    .spawn(move || run(&worker))
                    .expect("spawn digests"),
            );
        }
        shared.condition.notify_all();
        true
    }

    /// True while nothing is queued or running.
    pub fn is_idle(&self) -> bool {
        let state = self.shared.state();
        state.queue.is_empty() && state.active.is_none()
    }

    /// Stops the worker. A running job is canceled and keeps its in-progress
    /// status, so the next daemon resumes it.
    pub fn shutdown(&self) {
        self.shared.shutdown.store(true, Ordering::SeqCst);
        let thread = {
            let mut state = self.shared.state();
            state.queue.clear();
            if let Some((_, cancel)) = &state.active {
                cancel.store(true, Ordering::SeqCst);
            }
            self.shared.condition.notify_all();
            state.thread.take()
        };
        if let Some(thread) = thread {
            let deadline = Instant::now() + Duration::from_secs(3);
            while !thread.is_finished() && Instant::now() < deadline {
                thread::sleep(Duration::from_millis(10));
            }
            if thread.is_finished() {
                let _ = thread.join();
            }
        }
    }
}

fn run(shared: &Shared) {
    loop {
        let (id, cancel) = {
            let mut state = shared.state();
            loop {
                if shared.shutdown.load(Ordering::SeqCst) {
                    return;
                }
                if let Some(id) = state.queue.pop_front() {
                    let cancel = Arc::new(AtomicBool::new(false));
                    state.active = Some((id.clone(), cancel.clone()));
                    break (id, cancel);
                }
                state = shared
                    .condition
                    .wait(state)
                    .unwrap_or_else(|poison| poison.into_inner());
            }
        };
        if let Err(error) = process(shared, &id, &cancel) {
            eprintln!("[digests] {id}: {error}");
        }
        let mut state = shared.state();
        state.active = None;
        shared.condition.notify_all();
    }
}

/// One job: write the script unless `script.json` is there, record unless
/// `audio.m4a` and `timings.json` are, then mark the digest ready.
fn process(shared: &Shared, id: &str, cancel: &AtomicBool) -> Result<()> {
    let library = &shared.library;
    let digest = match library.get(id) {
        Ok(digest) => digest,
        Err(error) if error.class == "ArtifactValidationError" => return Ok(()),
        Err(error) => return Err(error),
    };
    if !digest.status.in_progress() {
        return Ok(());
    }
    let mut step = Status::WritingScript;
    let outcome = (|| -> Result<Option<f64>> {
        let script = match library.script(id) {
            Some(script) => script,
            None => {
                if library
                    .update(id, |digest| {
                        digest.status = Status::WritingScript;
                        digest.progress = Some("Writing the script".into());
                    })?
                    .is_none()
                {
                    return Ok(None);
                }
                let source = Source {
                    title_hint: digest.title.clone(),
                    kind: digest.source_kind.clone(),
                    text: fs::read_to_string(library.folder(id).join("source.txt"))?,
                    cut: digest.source_truncated,
                };
                let script = script::write_script(shared.writer.as_ref(), &source, cancel)?;
                let content = json::dumps_unicode(&script.to_value());
                if !library.write_file(id, "script.json", content.as_bytes())? {
                    return Ok(None);
                }
                script
            }
        };
        step = Status::Recording;
        let turns = script.dialogue.len();
        if library
            .update(id, |digest| {
                digest.title = script.title.clone();
                digest.summary = script.summary.clone();
                digest.status = Status::Recording;
                digest.progress = Some(format!("Recording 0 of {turns}"));
            })?
            .is_none()
        {
            return Ok(None);
        }
        if !library.recorded(id) {
            let folder = library.folder(id);
            shared.renderer.render(
                &folder.join("script.json"),
                &folder,
                &mut |turn, of| {
                    let _ = library.update(id, |digest| {
                        digest.progress = Some(format!("Recording {turn} of {of}"));
                    });
                },
                cancel,
            )?;
            if !library.recorded(id) {
                return Err(render::render_error("render_failed"));
            }
        }
        Ok(library
            .timings(id)
            .and_then(|timings| timings.as_dict()?.get("duration")?.py_float()))
    })();
    match outcome {
        Ok(duration) => {
            library.update(id, |digest| {
                digest.status = Status::Ready;
                digest.progress = None;
                digest.duration = duration;
            })?;
        }
        // A deleted digest is gone; at shutdown the next daemon resumes it.
        Err(error) if error.message == "canceled" => {}
        Err(error) => {
            let code = error_code(step, &error);
            library.update(id, |digest| {
                digest.status = Status::Failed;
                digest.progress = None;
                digest.error_message = Some(error_message(&code).to_string());
                digest.error_code = Some(code);
            })?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
