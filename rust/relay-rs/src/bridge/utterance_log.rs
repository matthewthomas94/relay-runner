//! RR-637: a local debug log of what each voice turn actually said, so
//! duplication between the messenger and the PM's final can be measured
//! (`scripts/voice-duplication-report`). The speech events log keeps only
//! hashes and decisions; this one keeps the spoken words.
//!
//! It is owner-only (0600) under the account's own name in `/tmp` (or in
//! `RELAY_BRIDGE_RUNTIME_DIR` when that is set), bounded, and never uploaded
//! or put in a support bundle. `RELAY_VOICE_UTTERANCE_LOG` moves it; an empty
//! value turns it off.

use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::sync::{LazyLock, Mutex};

use relay_artifacts::paths::per_user_tmp;

use crate::json::{self, Dict, Value};
use crate::support::{env_optional, env_text};

/// Past this size the older half of the log is dropped.
const SIZE_LIMIT: u64 = 512 * 1024;

static WRITES: LazyLock<Mutex<()>> = LazyLock::new(Mutex::default);

/// The log's path, or `None` when it is turned off.
pub fn path() -> Option<String> {
    match env_optional("RELAY_VOICE_UTTERANCE_LOG") {
        Some(path) if path.trim().is_empty() => None,
        Some(path) => Some(path),
        None => {
            let runtime_dir = env_text("RELAY_BRIDGE_RUNTIME_DIR");
            Some(if runtime_dir.is_empty() {
                per_user_tmp("relay_voice_utterances.jsonl")
            } else {
                format!(
                    "{}/relay_voice_utterances.jsonl",
                    runtime_dir.trim_end_matches('/')
                )
            })
        }
    }
}

/// Appends one utterance record; a failure is reported and never stops
/// speech.
pub fn record(entry: &Dict) {
    let Some(path) = path() else {
        return;
    };
    if let Err(error) = append(&path, entry) {
        eprintln!("[voice_bridge] Could not record the utterance debug log: {error}");
    }
}

fn append(path: &str, entry: &Dict) -> io::Result<()> {
    let _guard = WRITES
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if fs::metadata(path).is_ok_and(|metadata| metadata.len() > SIZE_LIMIT) {
        trim(path)?;
    }
    let mut file = OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o600)
        .open(path)?;
    // A file someone else made, or one made before this rule, is narrowed.
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    let line = json::dumps_compact_sorted(&Value::Dict(entry.clone()));
    file.write_all(format!("{line}\n").as_bytes())
}

/// Keeps the newer half of the log's lines.
fn trim(path: &str) -> io::Result<()> {
    let text = fs::read_to_string(path)?;
    let lines: Vec<&str> = text.lines().filter(|line| !line.is_empty()).collect();
    let kept = lines[lines.len() / 2..].join("\n");
    let temporary = format!("{path}.{}.tmp", std::process::id());
    {
        let mut file = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&temporary)?;
        file.write_all(format!("{kept}\n").as_bytes())?;
    }
    fs::rename(&temporary, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn records_are_owner_only_lines_and_the_log_stays_bounded() {
        let folder =
            std::env::temp_dir().join(format!("relay-utterance-log-{}", std::process::id()));
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir_all(&folder).unwrap();
        let path = folder
            .join("utterances.jsonl")
            .to_string_lossy()
            .into_owned();

        let mut entry = Dict::new();
        entry.insert("origin", "pm");
        entry.insert("text", "The tickets are queued.");
        append(&path, &entry).unwrap();
        append(&path, &entry).unwrap();
        let text = fs::read_to_string(&path).unwrap();
        assert_eq!(text.lines().count(), 2);
        assert!(text.contains(r#""origin":"pm""#));
        let mode = fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);

        entry.insert("text", "x".repeat(4096));
        while fs::metadata(&path).unwrap().len() <= SIZE_LIMIT {
            append(&path, &entry).unwrap();
        }
        append(&path, &entry).unwrap();
        assert!(fs::metadata(&path).unwrap().len() <= SIZE_LIMIT);
        assert_eq!(
            fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o600
        );
        let _ = fs::remove_dir_all(&folder);
    }
}
