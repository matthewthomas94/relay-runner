use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::AtomicUsize;

use super::render::SpeechRender;
use super::*;
use crate::notes::metadata::generation_error;

const FIXTURE: &str = include_str!("../../../../tests/fixtures/digests/notes.md");

fn temporary(label: &str) -> PathBuf {
    let path = std::env::temp_dir().join(format!("relay-digests-{label}-{}", util::uuid4_hex()));
    fs::create_dir_all(&path).unwrap();
    path
}

/// A script on the three-minute target: 37 turns of 15 words.
fn script_value() -> Value {
    let turn = |index: usize| {
        let mut turn = Dict::new();
        turn.insert("speaker", script::HOSTS[index % 2]);
        turn.insert(
            "text",
            "We counted the birds at the reservoir on three cold mornings this autumn, together.",
        );
        Value::Dict(turn)
    };
    let chapter = |title: &str, index: i64| {
        let mut chapter = Dict::new();
        chapter.insert("title", title);
        chapter.insert("turnIndex", index);
        Value::Dict(chapter)
    };
    let mut script = Dict::new();
    script.insert("title", "The autumn bird count");
    script.insert("summary", "Fewer teal and lapwing than last year.");
    script.insert("dialogue", (0..37).map(turn).collect::<Vec<_>>());
    script.insert(
        "chapters",
        vec![chapter("The count", 0), chapter("Why fewer", 20)],
    );
    Value::Dict(script)
}

/// Answers each call with the next reply, then with a good script.
#[derive(Default)]
struct Provider {
    replies: Mutex<VecDeque<Result<Value>>>,
    calls: AtomicUsize,
    payloads: Mutex<Vec<String>>,
}

impl ScriptProvider for Provider {
    fn call(&self, _prompt: &str, payload: &str, _cancel: &AtomicBool) -> Result<Value> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.payloads.lock().unwrap().push(payload.to_string());
        self.replies
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or_else(|| Ok(script_value()))
    }
}

/// Fails each call with the next queued code, then writes the files after
/// reporting every turn, recording what `digest.md` said meanwhile.
#[derive(Default)]
struct Recorder {
    failures: Mutex<VecDeque<&'static str>>,
    calls: AtomicUsize,
    progress_seen: Mutex<Vec<String>>,
}

impl Render for Recorder {
    fn render(
        &self,
        script: &Path,
        out: &Path,
        progress: &mut dyn FnMut(usize, usize),
        _cancel: &AtomicBool,
    ) -> Result<()> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        if let Some(code) = self.failures.lock().unwrap().pop_front() {
            return Err(render::render_error(code));
        }
        let script = Script::from_value(&json::parse(&fs::read_to_string(script)?).unwrap())
            .expect("the job writes a well-formed script");
        let total = script.dialogue.len();
        for turn in 1..=total {
            progress(turn, total);
        }
        let digest = Digest::parse(&fs::read_to_string(out.join("digest.md"))?).unwrap();
        self.progress_seen
            .lock()
            .unwrap()
            .push(digest.progress.unwrap_or_default());
        fs::write(out.join("audio.m4a"), b"audio")?;
        fs::write(out.join("timings.json"), r#"{"duration": 181.5}"#)?;
        Ok(())
    }
}

fn wait_idle(digests: &Digests) {
    let deadline = Instant::now() + Duration::from_secs(20);
    while !digests.is_idle() {
        assert!(Instant::now() < deadline, "the digest job did not finish");
        thread::sleep(Duration::from_millis(10));
    }
}

fn request(text: &str) -> NewDigest {
    NewDigest {
        title: "Field notes".into(),
        source_kind: "file".into(),
        file_name: "notes.md".into(),
        text: text.into(),
        ..NewDigest::default()
    }
}

fn created_id(body: &Dict) -> String {
    body.get("digest")
        .and_then(Value::as_dict)
        .unwrap()
        .string("id")
}

const FILES: [&str; 5] = [
    "digest.md",
    "source.txt",
    "script.json",
    "audio.m4a",
    "timings.json",
];

#[test]
fn a_digest_from_fixture_text_becomes_ready_with_all_five_files() {
    let root = temporary("ready");
    // The stubbed render command is a stand-in relay-speech binary.
    let binary = root.join("relay-speech");
    fs::write(
        &binary,
        r#"#!/bin/sh
[ "$1" = render ] && [ "$2" = --script ] && [ "$4" = --out ] || exit 2
[ -f "$3" ] || exit 3
echo '{"turn": 1, "of": 2}'
echo '{"turn": 2, "of": 2}'
printf audio > "$5/audio.m4a"
printf '{"title": "t", "duration": 181.5, "turns": [], "chapters": []}' > "$5/timings.json"
"#,
    )
    .unwrap();
    fs::set_permissions(&binary, fs::Permissions::from_mode(0o755)).unwrap();
    let provider = Arc::new(Provider::default());
    let digests = Digests::new(
        &root.join("digests"),
        provider.clone(),
        Arc::new(SpeechRender {
            binary: Box::new(move || Some(binary.clone())),
            timeout: Duration::from_secs(20),
        }),
    );
    let created = digests.create(&request(FIXTURE)).unwrap();
    let id = created_id(&created);
    let card = created.get("digest").and_then(Value::as_dict).unwrap();
    assert_eq!(card.string("source_kind"), "file");
    assert_eq!(card.string("file_name"), "notes.md");
    wait_idle(&digests);

    let digest = digests.library().get(&id).unwrap();
    assert_eq!(digest.status, Status::Ready);
    assert_eq!(digest.title, "The autumn bird count");
    assert_eq!(digest.summary, "Fewer teal and lapwing than last year.");
    assert_eq!(digest.duration, Some(181.5));
    assert_eq!(digest.progress, None);
    assert!(!digest.source_truncated);
    let folder = digests.library().folder(&id);
    for name in FILES {
        assert!(folder.join(name).is_file(), "{name} is missing");
    }
    assert_eq!(
        fs::read_to_string(folder.join("source.txt")).unwrap(),
        FIXTURE.trim()
    );
    let markdown = fs::read_to_string(folder.join("digest.md")).unwrap();
    assert!(markdown.starts_with(&format!("---\nid: \"{id}\"\n")));
    assert!(markdown.contains("status: \"ready\"\n"));
    assert!(markdown.ends_with("---\n\nFewer teal and lapwing than last year.\n"));

    // The source reached the writer as quoted material.
    let payload = json::parse(&provider.payloads.lock().unwrap()[0]).unwrap();
    let source = payload
        .as_dict()
        .and_then(|payload| payload.get("source_material"))
        .and_then(Value::as_dict)
        .unwrap();
    assert_eq!(source.string("text"), FIXTURE.trim());
    assert_eq!(source.string("title_hint"), "Field notes");

    let detail = digests.get(&id).unwrap();
    let detail = detail.get("digest").and_then(Value::as_dict).unwrap();
    assert_eq!(
        detail.string("audio_path"),
        folder.join("audio.m4a").to_string_lossy()
    );
    assert!(detail.get("script").and_then(Value::as_dict).is_some());
    let list = digests.list().unwrap();
    assert_eq!(list.string("total_count"), "1");

    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn progress_is_written_into_the_digest_while_recording() {
    let root = temporary("progress");
    let recorder = Arc::new(Recorder::default());
    let digests = Digests::new(&root, Arc::new(Provider::default()), recorder.clone());
    let id = created_id(&digests.create(&request(FIXTURE)).unwrap());
    wait_idle(&digests);
    assert_eq!(
        *recorder.progress_seen.lock().unwrap(),
        ["Recording 37 of 37"]
    );
    assert_eq!(digests.library().get(&id).unwrap().status, Status::Ready);
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn a_retry_after_a_script_failure_resumes_at_the_script() {
    let root = temporary("retry-script");
    let provider = Arc::new(Provider::default());
    provider
        .replies
        .lock()
        .unwrap()
        .push_back(Err(generation_error("subscription_unverified")));
    let recorder = Arc::new(Recorder::default());
    let digests = Digests::new(&root, provider.clone(), recorder.clone());
    let id = created_id(&digests.create(&request(FIXTURE)).unwrap());
    wait_idle(&digests);

    let failed = digests.library().get(&id).unwrap();
    assert_eq!(failed.status, Status::Failed);
    assert_eq!(
        failed.error_code.as_deref(),
        Some("subscription_unverified")
    );
    assert!(failed.error_message.unwrap().contains("claude auth login"));
    assert!(!digests.library().folder(&id).join("script.json").exists());
    assert_eq!(recorder.calls.load(Ordering::SeqCst), 0);

    let retried = digests.retry(&id).unwrap();
    let card = retried.get("digest").and_then(Value::as_dict).unwrap();
    assert_eq!(card.string("status"), "extracted");
    assert!(matches!(card.get("error_code"), Some(Value::Null)));
    wait_idle(&digests);
    assert_eq!(digests.library().get(&id).unwrap().status, Status::Ready);
    assert_eq!(provider.calls.load(Ordering::SeqCst), 2);
    assert_eq!(recorder.calls.load(Ordering::SeqCst), 1);
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn a_rejected_script_fails_after_three_tries() {
    let root = temporary("retry-invalid");
    let provider = Arc::new(Provider::default());
    let mut short = script_value();
    if let Value::Dict(script) = &mut short {
        script.insert(
            "dialogue",
            vec![Value::Dict({
                let mut turn = Dict::new();
                turn.insert("speaker", "isabella");
                turn.insert("text", "Too short.");
                turn
            })],
        );
        script.insert(
            "chapters",
            vec![Value::Dict({
                let mut chapter = Dict::new();
                chapter.insert("title", "All");
                chapter.insert("turnIndex", 0_i64);
                chapter
            })],
        );
    }
    for _ in 0..3 {
        provider
            .replies
            .lock()
            .unwrap()
            .push_back(Ok(short.clone()));
    }
    let digests = Digests::new(&root, provider.clone(), Arc::new(Recorder::default()));
    let id = created_id(&digests.create(&request(FIXTURE)).unwrap());
    wait_idle(&digests);
    let failed = digests.library().get(&id).unwrap();
    assert_eq!(failed.error_code.as_deref(), Some("script_invalid"));
    assert_eq!(provider.calls.load(Ordering::SeqCst), 3);
    // A retry writes it again and, with a good script, finishes.
    digests.retry(&id).unwrap();
    wait_idle(&digests);
    assert_eq!(digests.library().get(&id).unwrap().status, Status::Ready);
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn a_retry_after_a_recording_failure_keeps_the_script() {
    let root = temporary("retry-render");
    let provider = Arc::new(Provider::default());
    let recorder = Arc::new(Recorder::default());
    recorder
        .failures
        .lock()
        .unwrap()
        .push_back("voices_unavailable");
    let digests = Digests::new(&root, provider.clone(), recorder.clone());
    let id = created_id(&digests.create(&request(FIXTURE)).unwrap());
    wait_idle(&digests);

    let failed = digests.library().get(&id).unwrap();
    assert_eq!(failed.status, Status::Failed);
    assert_eq!(failed.error_code.as_deref(), Some("voices_unavailable"));
    // The script step finished before recording failed.
    assert_eq!(failed.title, "The autumn bird count");
    assert!(digests.library().folder(&id).join("script.json").is_file());

    digests.retry(&id).unwrap();
    wait_idle(&digests);
    assert_eq!(digests.library().get(&id).unwrap().status, Status::Ready);
    assert_eq!(
        provider.calls.load(Ordering::SeqCst),
        1,
        "the script is reused"
    );
    assert_eq!(recorder.calls.load(Ordering::SeqCst), 2);
    // A ready digest is not retried.
    assert_eq!(digests.retry(&id).unwrap_err().class, "ValueError");
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn an_interrupted_job_is_resumed_when_the_daemon_starts() {
    let root = temporary("recover");
    // A previous daemon wrote the script and stopped while recording.
    let library = DigestLibrary::new(&root);
    let digest = library.create(&request(FIXTURE)).unwrap();
    library
        .write_file(
            &digest.id,
            "script.json",
            json::dumps(&script_value()).as_bytes(),
        )
        .unwrap();
    library
        .update(&digest.id, |digest| {
            digest.status = Status::Recording;
            digest.progress = Some("Recording 3 of 37".into());
        })
        .unwrap();
    let finished = library.create(&request(FIXTURE)).unwrap();
    library
        .update(&finished.id, |digest| digest.status = Status::Failed)
        .unwrap();

    let provider = Arc::new(Provider::default());
    let recorder = Arc::new(Recorder::default());
    let digests = Digests::new(&root, provider.clone(), recorder.clone());
    assert_eq!(digests.recover(), 1);
    wait_idle(&digests);
    assert_eq!(
        digests.library().get(&digest.id).unwrap().status,
        Status::Ready
    );
    assert_eq!(provider.calls.load(Ordering::SeqCst), 0);
    assert_eq!(recorder.calls.load(Ordering::SeqCst), 1);
    assert_eq!(
        digests.library().get(&finished.id).unwrap().status,
        Status::Failed
    );
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn a_long_source_is_cut_and_says_so() {
    let root = temporary("cut");
    let library = DigestLibrary::new(&root);
    let text = "word ".repeat(30_000);
    let digest = library.create(&request(&text)).unwrap();
    assert!(digest.source_truncated);
    let source = fs::read_to_string(library.folder(&digest.id).join("source.txt")).unwrap();
    assert!(source.chars().count() <= SOURCE_CHAR_LIMIT);
    assert!(source.ends_with("word"));
    let markdown = fs::read_to_string(library.folder(&digest.id).join("digest.md")).unwrap();
    assert!(markdown.contains("source_truncated: true\n"));
    assert!(markdown.ends_with(&format!("{CUT_NOTICE}\n")));
    // The notice is not part of the summary when read back.
    let mut summarized = digest.clone();
    summarized.summary = "A summary.".into();
    assert_eq!(Digest::parse(&summarized.render()).unwrap(), summarized);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn requests_and_ids_are_checked_and_delete_removes_the_folder() {
    let root = temporary("checks");
    let digests = Digests::new(
        &root,
        Arc::new(Provider::default()),
        Arc::new(Recorder::default()),
    );
    let refused = |request: NewDigest| digests.create(&request).unwrap_err().class;
    assert_eq!(
        refused(NewDigest {
            source_kind: "podcast".into(),
            ..request(FIXTURE)
        }),
        "ValueError"
    );
    assert_eq!(
        refused(NewDigest {
            source_kind: "url".into(),
            source_url: "file:///etc/passwd".into(),
            ..request(FIXTURE)
        }),
        "ValueError"
    );
    assert_eq!(refused(request("  \n ")), "ValueError");
    assert_eq!(digests.get("../notes").unwrap_err().class, "ValueError");
    assert_eq!(
        digests
            .get("digest-0123456789abcdef0123456789abcdef")
            .unwrap_err()
            .class,
        "ArtifactValidationError"
    );

    let url = digests
        .create(&NewDigest {
            title: "An article".into(),
            source_kind: "url".into(),
            source_url: "https://example.com/a".into(),
            text: FIXTURE.into(),
            ..NewDigest::default()
        })
        .unwrap();
    let id = created_id(&url);
    let card = url.get("digest").and_then(Value::as_dict).unwrap();
    assert_eq!(card.string("source_url"), "https://example.com/a");
    assert!(matches!(card.get("file_name"), Some(Value::Null)));
    wait_idle(&digests);
    let deleted = digests.delete(&id).unwrap();
    assert!(matches!(deleted.get("deleted"), Some(Value::Bool(true))));
    assert!(!digests.library().folder(&id).exists());
    assert_eq!(
        digests.get(&id).unwrap_err().class,
        "ArtifactValidationError"
    );
    digests.shutdown();
    let _ = fs::remove_dir_all(&root);
}
