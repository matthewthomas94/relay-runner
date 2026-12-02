//! RR-607: what the messenger already said for a voice command, kept where
//! the foreground PM can read it with `relay-rs reply --context` before its
//! final, so the two voices sound like one speaker.
//!
//! One record per session, beside its claim file, keyed by the command it
//! answered. It is written after the messenger's speech is queued, so it
//! never delays the first sentence. A reply the user dismissed, or one a
//! newer command replaced before it finished playing, is marked so the PM
//! does not rely on words the user never heard.

use std::sync::{LazyLock, Mutex};

use crate::json::{Dict, Value};
use crate::reply::{
    STATUS_INTERRUPTED, STATUS_SPOKEN, STATUS_SUPERSEDED, messenger_reply_path as record_path,
};
use crate::support::{atomic_write_json, read_json_file, relay_command_key};

use super::settings::settings;
use super::speech::session_key_for_command;
use super::targets::{self, VoiceTarget};

type Key = (i64, String);

/// Serialises the record's read-modify-write between the messenger thread
/// and the marking threads.
static RECORDS: LazyLock<Mutex<()>> = LazyLock::new(Mutex::default);

/// The messenger's user-turn reply role in its speech metadata: `answer`
/// for a conversational answer, `handoff` for an acknowledgement. Other
/// messenger speech (clarifications, lifecycle, fallbacks) is not recorded.
pub fn reply_role(metadata: &Dict) -> Option<&'static str> {
    if !metadata
        .get("source")
        .is_some_and(|source| source.is_str("messenger"))
    {
        return None;
    }
    match metadata.get("kind").and_then(Value::as_str) {
        Some("conversation") => Some("answer"),
        Some("handoff") => Some("handoff"),
        _ => None,
    }
}

/// The claim file of the session a command targeted, else the bridge's own.
fn claim_path_for(seq: i64, id: &str) -> String {
    let session_key = session_key_for_command(Some(seq), Some(id), &settings().command_state_file);
    targets::voice_target_for(&session_key)
        .map(|target| target.claim_path)
        .unwrap_or_else(|| settings().claim_file.clone())
}

/// Records the messenger's spoken user-turn reply for its command.
pub fn record_spoken(seq: i64, id: &str, text: &str, metadata: &Dict) {
    let Some(role) = reply_role(metadata) else {
        return;
    };
    write_record(&record_path(&claim_path_for(seq, id)), seq, id, role, text);
}

fn write_record(path: &str, seq: i64, id: &str, role: &str, text: &str) {
    let text = text.trim();
    if text.is_empty() {
        return;
    }
    let mut record = Dict::new();
    record.insert("relay_command_seq", seq);
    record.insert("relay_command_id", id);
    record.insert("role", role);
    record.insert("text", text);
    record.insert("status", STATUS_SPOKEN);
    let _guard = RECORDS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Err(error) = atomic_write_json(path, &Value::Dict(record)) {
        eprintln!(
            "[voice_bridge] Could not record the messenger reply: {}",
            error.0
        );
    }
}

/// Whether the messenger's reply for a command finished playing, from the
/// speech service's played coverage. Spoken text may be normalised for
/// speech, so the reply is matched by its lifecycle role.
fn reply_played(coverage: &[Dict], role: &str) -> bool {
    let expected = if role == "answer" {
        "conversation"
    } else {
        "acknowledgement"
    };
    coverage.iter().any(|item| {
        item.get("lifecycle_role")
            .is_some_and(|value| value.is_str(expected))
    })
}

/// Marks a recorded reply `status` when it had not finished playing. A
/// record for `keep` (the newer command itself) is left alone.
fn mark_unheard(
    path: &str,
    status: &str,
    keep: Option<&Key>,
    played: &dyn Fn(i64, &str) -> Vec<Dict>,
) {
    let _guard = RECORDS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut record = read_json_file(path);
    let Some(key) = relay_command_key(&record) else {
        return;
    };
    if keep == Some(&key)
        || !record
            .get("status")
            .is_some_and(|value| value.is_str(STATUS_SPOKEN))
    {
        return;
    }
    if reply_played(&played(key.0, &key.1), &record.text("role")) {
        return;
    }
    record.insert("status", status);
    if let Err(error) = atomic_write_json(path, &Value::Dict(record)) {
        eprintln!(
            "[voice_bridge] Could not mark the messenger reply: {}",
            error.0
        );
    }
}

/// The record files of `target`, or of every live session.
fn record_paths(target: Option<&VoiceTarget>) -> Vec<String> {
    let mut claims: Vec<String> = match target {
        Some(target) => vec![target.claim_path.clone()],
        None => targets::live_voice_targets()
            .into_iter()
            .map(|target| target.claim_path)
            .collect(),
    };
    if claims.is_empty() {
        claims.push(settings().claim_file.clone());
    }
    let mut paths: Vec<String> = claims.iter().map(|claim| record_path(claim)).collect();
    paths.dedup();
    paths
}

/// Off the control path: marks each reply the user stopped before it
/// finished as `interrupted`.
pub fn note_interrupted(bridge: &'static super::context::Bridge, target: Option<&VoiceTarget>) {
    let paths = record_paths(target);
    let _ = std::thread::Builder::new()
        .name("relay-messenger-reply".into())
        .spawn(move || {
            let played = |seq: i64, id: &str| bridge.speech().played_coverage(seq, id);
            for path in &paths {
                mark_unheard(path, STATUS_INTERRUPTED, None, &played);
            }
        });
}

/// Off the turn path: a new command for a session marks that session's
/// earlier, unfinished reply `superseded`.
pub fn note_superseded(
    bridge: &'static super::context::Bridge,
    target: Option<&VoiceTarget>,
    command: &Dict,
) {
    let Some(newer) = relay_command_key(command) else {
        return;
    };
    let claim = target.map_or_else(
        || settings().claim_file.clone(),
        |target| target.claim_path.clone(),
    );
    let path = record_path(&claim);
    let _ = std::thread::Builder::new()
        .name("relay-messenger-reply".into())
        .spawn(move || {
            let played = |seq: i64, id: &str| bridge.speech().played_coverage(seq, id);
            mark_unheard(&path, STATUS_SUPERSEDED, Some(&newer), &played);
        });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json;
    use crate::reply::messenger_context;

    fn folder(name: &str) -> String {
        let folder = std::env::temp_dir().join(format!(
            "relay-rs-messenger-reply-{name}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&folder);
        std::fs::create_dir_all(&folder).unwrap();
        folder.to_string_lossy().into_owned()
    }

    fn claim(folder: &str, seq: i64, id: &str) -> String {
        let path = format!("{folder}/voice_cmd_claimed.json");
        std::fs::write(
            &path,
            format!(r#"{{"relay_command_seq": {seq}, "relay_command_id": "{id}"}}"#),
        )
        .unwrap();
        path
    }

    fn metadata(kind: &str) -> Dict {
        match json::parse(&format!(r#"{{"source": "messenger", "kind": "{kind}"}}"#)) {
            Some(Value::Dict(dict)) => dict,
            _ => unreachable!(),
        }
    }

    fn coverage(role: &str) -> Vec<Dict> {
        let mut item = Dict::new();
        item.insert("lifecycle_role", role);
        vec![item]
    }

    #[test]
    fn only_the_messengers_user_turn_reply_is_recorded() {
        assert_eq!(reply_role(&metadata("conversation")), Some("answer"));
        assert_eq!(reply_role(&metadata("handoff")), Some("handoff"));
        assert_eq!(reply_role(&metadata("clarification")), None);
        assert_eq!(reply_role(&metadata("progress")), None);
        let mut fallback = metadata("handoff");
        fallback.insert("source", "fallback");
        assert_eq!(reply_role(&fallback), None);
    }

    #[test]
    fn the_spoken_reply_is_readable_for_its_own_command_only() {
        let folder = folder("own");
        let claim_path = claim(&folder, 7, "cmd-7");
        write_record(
            &record_path(&claim_path),
            7,
            "cmd-7",
            "handoff",
            " Checking why the notch says planning. ",
        );
        let context = messenger_context(&claim_path);
        assert!(
            context.contains("\"Checking why the notch says planning.\""),
            "{context}"
        );
        assert!(context.contains("acknowledgement"), "{context}");
        assert!(context.contains("The user heard"), "{context}");

        // A later command never sees the earlier command's reply.
        claim(&folder, 8, "cmd-8");
        let context = messenger_context(&claim_path);
        assert!(!context.contains("notch"), "{context}");
        assert!(context.starts_with("Nothing has been said"), "{context}");
    }

    #[test]
    fn a_dismissed_reply_is_marked_interrupted_unless_it_finished_playing() {
        let folder = folder("interrupted");
        let claim_path = claim(&folder, 7, "cmd-7");
        let path = record_path(&claim_path);
        write_record(&path, 7, "cmd-7", "answer", "It's in Notes.");
        mark_unheard(&path, STATUS_INTERRUPTED, None, &|_, _| {
            coverage("conversation")
        });
        assert_eq!(read_json_file(&path).string("status"), STATUS_SPOKEN);

        mark_unheard(&path, STATUS_INTERRUPTED, None, &|_, _| Vec::new());
        assert_eq!(read_json_file(&path).string("status"), STATUS_INTERRUPTED);
        let context = messenger_context(&claim_path);
        assert!(context.contains("interrupted"), "{context}");
        assert!(context.contains("may not have heard"), "{context}");

        // A mark never overwrites an earlier one.
        mark_unheard(&path, STATUS_SUPERSEDED, None, &|_, _| Vec::new());
        assert_eq!(read_json_file(&path).string("status"), STATUS_INTERRUPTED);
    }

    #[test]
    fn a_newer_command_marks_an_unfinished_reply_superseded_but_not_its_own() {
        let folder = folder("superseded");
        let claim_path = claim(&folder, 7, "cmd-7");
        let path = record_path(&claim_path);
        write_record(&path, 7, "cmd-7", "handoff", "Looking at the History tab.");
        let newer = (8, "cmd-8".to_string());
        mark_unheard(&path, STATUS_SUPERSEDED, Some(&newer), &|_, _| Vec::new());
        assert_eq!(read_json_file(&path).string("status"), STATUS_SUPERSEDED);
        assert!(messenger_context(&claim_path).contains("replaced"));

        // The newer command's own reply, recorded first, stays spoken.
        write_record(&path, 8, "cmd-8", "handoff", "Checking that now.");
        mark_unheard(&path, STATUS_SUPERSEDED, Some(&newer), &|_, _| Vec::new());
        assert_eq!(read_json_file(&path).string("status"), STATUS_SPOKEN);

        // A finished acknowledgement stays heard.
        write_record(&path, 7, "cmd-7", "handoff", "Looking at the History tab.");
        mark_unheard(&path, STATUS_SUPERSEDED, Some(&newer), &|_, _| {
            coverage("acknowledgement")
        });
        assert_eq!(read_json_file(&path).string("status"), STATUS_SPOKEN);
    }
}
