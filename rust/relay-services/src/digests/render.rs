//! Recording a digest with `relay-speech render` (RR-624) as a child
//! process. It writes `audio.m4a` and `timings.json` into the digest's folder
//! and prints `{"turn": n, "of": total}` per finished turn, which becomes the
//! digest's "Recording n of total". The job queue runs one digest at a time,
//! so at most one render runs.

use std::io::{BufRead, BufReader, Read};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use relay_intents::json::{self, Value};

use crate::{Error, Result};

/// A twelve-minute digest records in about as long as it plays; this leaves
/// room for a busy machine.
pub const RENDER_TIMEOUT: Duration = Duration::from_secs(60 * 60);
/// Kept from the end of stderr, to recognise a failure.
const STDERR_LIMIT: usize = 4_096;

/// `RenderError(code)`: `render_unavailable`, `voices_unavailable`,
/// `render_failed`, `render_timeout` or `canceled`.
pub fn render_error(code: &str) -> Error {
    Error::new("RenderError", code)
}

/// What records a script: `relay-speech render`, or a stub in tests.
/// `progress(turn, of)` is called after each finished turn.
pub trait Render: Send + Sync {
    fn render(
        &self,
        script: &Path,
        out: &Path,
        progress: &mut dyn FnMut(usize, usize),
        cancel: &AtomicBool,
    ) -> Result<()>;
}

/// `RELAY_SPEECH_BINARY`, else the relay-speech beside this binary: both
/// ship in the app's `Contents/MacOS`, as the bridge finds it.
pub fn speech_binary() -> Option<PathBuf> {
    let configured = std::env::var("RELAY_SPEECH_BINARY").unwrap_or_default();
    let candidate = if configured.trim().is_empty() {
        std::env::current_exe().ok()?.parent()?.join("relay-speech")
    } else {
        PathBuf::from(configured.trim())
    };
    std::fs::metadata(&candidate)
        .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
        .then_some(candidate)
}

/// The production recorder.
pub struct SpeechRender {
    pub binary: Box<dyn Fn() -> Option<PathBuf> + Send + Sync>,
    pub timeout: Duration,
}

impl SpeechRender {
    pub fn new() -> Self {
        Self {
            binary: Box::new(speech_binary),
            timeout: RENDER_TIMEOUT,
        }
    }
}

impl Default for SpeechRender {
    fn default() -> Self {
        Self::new()
    }
}

/// `{"turn": n, "of": total}`, or `None` for any other line.
fn progress_line(line: &str) -> Option<(usize, usize)> {
    let Some(Value::Dict(fields)) = json::parse(line.trim()) else {
        return None;
    };
    let number = |key: &str| match fields.get(key) {
        Some(Value::Int(value)) if *value >= 0 => Some(*value as usize),
        _ => None,
    };
    Some((number("turn")?, number("of")?))
}

impl Render for SpeechRender {
    fn render(
        &self,
        script: &Path,
        out: &Path,
        progress: &mut dyn FnMut(usize, usize),
        cancel: &AtomicBool,
    ) -> Result<()> {
        let binary = (self.binary)().ok_or_else(|| render_error("render_unavailable"))?;
        let mut child = Command::new(binary)
            .arg("render")
            .arg("--script")
            .arg(script)
            .arg("--out")
            .arg(out)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0)
            .spawn()
            .map_err(|_| render_error("render_unavailable"))?;
        let pid = child.id() as libc::pid_t;
        let stdout = child.stdout.take().expect("piped stdout");
        let (sender, lines) = mpsc::channel::<String>();
        thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if sender.send(line).is_err() {
                    break;
                }
            }
        });
        let mut stderr = child.stderr.take().expect("piped stderr");
        let errors = thread::spawn(move || {
            let mut kept = Vec::new();
            let mut buffer = [0u8; 4096];
            while let Ok(read) = stderr.read(&mut buffer) {
                if read == 0 {
                    break;
                }
                kept.extend_from_slice(&buffer[..read]);
                if kept.len() > STDERR_LIMIT {
                    kept.drain(..kept.len() - STDERR_LIMIT);
                }
            }
            String::from_utf8_lossy(&kept).into_owned()
        });
        let deadline = Instant::now() + self.timeout;
        let outcome = (|| {
            loop {
                if cancel.load(Ordering::SeqCst) {
                    return Err(render_error("canceled"));
                }
                if Instant::now() >= deadline {
                    return Err(render_error("render_timeout"));
                }
                match lines.recv_timeout(Duration::from_millis(100)) {
                    Ok(line) => {
                        if let Some((turn, of)) = progress_line(&line) {
                            progress(turn, of);
                        }
                    }
                    Err(RecvTimeoutError::Timeout) => {}
                    Err(RecvTimeoutError::Disconnected) => break,
                }
            }
            loop {
                match child.try_wait() {
                    Ok(Some(status)) => return Ok(status.success()),
                    Err(_) => return Ok(false),
                    Ok(None) if cancel.load(Ordering::SeqCst) => {
                        return Err(render_error("canceled"));
                    }
                    Ok(None) if Instant::now() >= deadline => {
                        return Err(render_error("render_timeout"));
                    }
                    Ok(None) => thread::sleep(Duration::from_millis(20)),
                }
            }
        })();
        // SAFETY: signalling the process group the child leads.
        unsafe {
            libc::killpg(pid, libc::SIGKILL);
        }
        let _ = child.wait();
        let stderr = errors.join().unwrap_or_default();
        match outcome? {
            true => Ok(()),
            false if stderr.contains("Kokoro model was not found") => {
                Err(render_error("voices_unavailable"))
            }
            false => {
                // The reason names the step, never the script's text.
                if let Some(reason) = stderr.lines().rev().find(|line| !line.trim().is_empty()) {
                    eprintln!("[digests] {}", reason.chars().take(300).collect::<String>());
                }
                Err(render_error("render_failed"))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::Mutex;

    /// A stand-in `relay-speech` that prints progress and writes the files.
    fn stub(directory: &Path, body: &str) -> PathBuf {
        let path = directory.join("relay-speech");
        fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    fn recorder(binary: PathBuf) -> SpeechRender {
        SpeechRender {
            binary: Box::new(move || Some(binary.clone())),
            timeout: Duration::from_secs(20),
        }
    }

    fn directory(label: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "relay-digest-render-{label}-{}",
            crate::notes::util::uuid4_hex()
        ));
        fs::create_dir_all(&path).unwrap();
        path
    }

    #[test]
    fn progress_lines_are_passed_on_and_the_files_are_written() {
        let root = directory("ok");
        let binary = stub(
            &root,
            r#"[ "$1" = render ] && [ "$2" = --script ] && [ "$4" = --out ] || exit 2
echo '{"turn": 1, "of": 2}'
echo 'noise'
echo '{"turn": 2, "of": 2}'
printf audio > "$5/audio.m4a"
printf '{"duration": 3.5}' > "$5/timings.json""#,
        );
        let seen = Mutex::new(Vec::new());
        recorder(binary)
            .render(
                &root.join("script.json"),
                &root,
                &mut |turn, of| seen.lock().unwrap().push((turn, of)),
                &AtomicBool::new(false),
            )
            .unwrap();
        assert_eq!(*seen.lock().unwrap(), [(1, 2), (2, 2)]);
        assert!(root.join("audio.m4a").exists() && root.join("timings.json").exists());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn failures_have_codes() {
        let root = directory("fail");
        let missing = stub(
            &root,
            "echo 'relay-speech render: the Kokoro model was not found; open Relay Runner' >&2; exit 1",
        );
        let run = |binary: PathBuf, cancel: bool| {
            recorder(binary)
                .render(
                    &root.join("script.json"),
                    &root,
                    &mut |_, _| {},
                    &AtomicBool::new(cancel),
                )
                .unwrap_err()
                .message
        };
        assert_eq!(run(missing, false), "voices_unavailable");
        let failing = stub(&root, "echo 'could not encode' >&2; exit 1");
        assert_eq!(run(failing, false), "render_failed");
        let slow = stub(&root, "sleep 30");
        assert_eq!(run(slow, true), "canceled");
        let none = SpeechRender {
            binary: Box::new(|| None),
            timeout: Duration::from_secs(1),
        };
        assert_eq!(
            none.render(&root, &root, &mut |_, _| {}, &AtomicBool::new(false))
                .unwrap_err()
                .message,
            "render_unavailable"
        );
        let _ = fs::remove_dir_all(&root);
    }
}
