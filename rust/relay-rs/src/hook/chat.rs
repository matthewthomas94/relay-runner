//! The session's chat journal (RR-556): what the Workspace chat shows of a
//! turn that the bridge never carries in full. `UserPromptSubmit` records the
//! user's turn and `Stop` the provider's whole final message, one JSON line
//! each in `<RELAY_SESSION_SPOOL_DIR>/relay_chat_events.jsonl`, for Claude and
//! Codex alike. The file sits in the session's private spool beside the claim
//! that already holds the prompt, is mode 0600, and goes when the spool does.
//! A session without a spool (a manual bridge) keeps no journal.

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};

use super::Event;
use super::turns::prompt_matches_claim;
use crate::json::{self, Dict, Value};
use crate::sha256;
use crate::support::{read_json_file, relay_command_key};

/// The journal's file name inside the session spool.
pub const FILE_NAME: &str = "relay_chat_events.jsonl";
/// The longest text one entry keeps; a longer one is cut and marked.
const TEXT_LIMIT: usize = 200_000;

/// The journal's path for a spool directory; empty without one.
pub fn journal_path(spool_dir: &str) -> String {
    if spool_dir.is_empty() {
        return String::new();
    }
    format!("{}/{FILE_NAME}", spool_dir.trim_end_matches('/'))
}

fn bounded(text: &str) -> (&str, bool) {
    if text.len() <= TEXT_LIMIT {
        return (text, false);
    }
    let mut end = TEXT_LIMIT;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    (&text[..end], true)
}

fn entry(event: &Event, kind: &str, text: &str) -> Dict {
    let (text, truncated) = bounded(text);
    let mut entry = Dict::new();
    entry.insert("kind", kind);
    entry.insert("text", text);
    entry.insert("at", event.now);
    if truncated {
        entry.insert("truncated", true);
    }
    entry
}

/// One compact line, mode 0600. A journal that cannot be written is skipped:
/// the chat never fails a provider's turn.
fn append(event: &Event, entry: Dict) {
    let path = &event.settings.chat_journal_path;
    let line = json::dumps_compact_sorted(&Value::Dict(entry)) + "\n";
    let opened = OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .open(path);
    if let Ok(mut file) = opened
        && file.write_all(line.as_bytes()).is_ok()
    {
        let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
    }
}

/// `UserPromptSubmit`: the user's turn. A prompt that is the claimed Relay
/// command is recorded as the words the user gave, with the command it is
/// and where it came from; any other prompt was typed into the terminal. A
/// provider continuation and the app's own context continuation are not the
/// user's words and are left out.
pub fn record_prompt(event: &Event) {
    if event.settings.chat_journal_path.is_empty() {
        return;
    }
    let payload = event.payload;
    let Some(prompt) = payload
        .get("prompt")
        .and_then(Value::as_str)
        .filter(|prompt| !prompt.is_empty())
    else {
        return;
    };
    if payload.truthy("parent_tool_use_id").is_some() || payload.truthy("parentToolUseId").is_some()
    {
        return;
    }
    if is_provider_notification(prompt) {
        return;
    }
    let claim = read_json_file(&event.settings.claim_path);
    if !claim.is_empty() && prompt_matches_claim(prompt, &claim) {
        let spoken = claim.text("source_text");
        let mut user = entry(
            event,
            "user",
            if spoken.is_empty() { prompt } else { &spoken },
        );
        user.insert("origin", "relay");
        if let Some((seq, id)) = relay_command_key(&claim) {
            user.insert("relay_command_seq", seq);
            user.insert("relay_command_id", id);
        }
        for copied in ["input_source", "device_id"] {
            if let Some(value) = claim.truthy(copied) {
                user.insert(copied, value.clone());
            }
        }
        append(event, user);
        return;
    }
    let evidence = read_json_file(&event.settings.manual_submissions_path);
    if evidence.present("continuation_source").is_some()
        && evidence.text("prompt_sha256") == sha256::hex_digest(prompt.as_bytes())
    {
        return;
    }
    let mut user = entry(event, "user", prompt);
    user.insert("origin", "manual");
    append(event, user);
}

/// Claude Code submits a background task's completion to the agent as a
/// prompt of its own. It is not the user's turn, and the chat showed its XML
/// as a message the user typed.
fn is_provider_notification(prompt: &str) -> bool {
    prompt.trim_start().starts_with("<task-notification>")
}

/// `Stop` and `StopFailure`: the provider's whole final message, or an entry
/// without text that only ends the turn.
pub fn record_final(event: &Event, name: &str) {
    if event.settings.chat_journal_path.is_empty() {
        return;
    }
    let text = if name == "Stop" {
        event.payload.text("last_assistant_message")
    } else {
        String::new()
    };
    let mut reply = entry(event, "final", &text);
    if name == "StopFailure" {
        reply.insert("failed", true);
    }
    append(event, reply);
}

/// `PreCompact` and `PostCompact`: the provider is compacting its context, so
/// the chat can show it. `trigger` is Claude's `auto` or `manual`.
pub fn record_compaction(event: &Event, name: &str) {
    if event.settings.chat_journal_path.is_empty() {
        return;
    }
    let stage = if name == "PreCompact" {
        "started"
    } else {
        "finished"
    };
    let mut record = entry(event, "compaction", "");
    record.insert("stage", stage);
    let trigger = event.payload.text("trigger");
    if !trigger.is_empty() {
        record.insert("trigger", trigger.as_str());
    }
    append(event, record);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compaction_is_journaled_for_the_chat() {
        let dir =
            std::env::temp_dir().join(format!("relay-chat-compaction-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let mut settings = super::super::Settings::from_environment();
        settings.chat_journal_path = journal_path(dir.to_str().unwrap());
        let _ = fs::remove_file(&settings.chat_journal_path);
        let mut payload = Dict::new();
        payload.insert("trigger", "auto");
        let event = Event {
            settings: &settings,
            payload: &payload,
            now: 12.0,
            ownership: None,
            environment_provider_session_id: None,
        };
        record_compaction(&event, "PreCompact");
        record_compaction(&event, "PostCompact");
        let journal = fs::read_to_string(&settings.chat_journal_path).unwrap();
        let lines: Vec<&str> = journal.lines().collect();
        assert_eq!(lines.len(), 2);
        assert!(lines[0].contains("\"kind\":\"compaction\""), "{}", lines[0]);
        assert!(lines[0].contains("\"stage\":\"started\""), "{}", lines[0]);
        assert!(lines[0].contains("\"trigger\":\"auto\""), "{}", lines[0]);
        assert!(lines[1].contains("\"stage\":\"finished\""), "{}", lines[1]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn no_spool_means_no_journal() {
        assert_eq!(journal_path(""), "");
        assert_eq!(
            journal_path("/tmp/relay-sessions/abc/"),
            "/tmp/relay-sessions/abc/relay_chat_events.jsonl"
        );
    }

    #[test]
    fn a_background_task_notice_is_not_the_users_turn() {
        assert!(is_provider_notification(
            "<task-notification>\n<task-id>b5kovb11q</task-id>\n<status>completed</status>\n</task-notification>"
        ));
        assert!(is_provider_notification("\n<task-notification>"));
        assert!(!is_provider_notification(
            "Why does the build show <task-notification>?"
        ));
        assert!(!is_provider_notification("testing"));
    }

    #[test]
    fn long_text_is_cut_on_a_character_boundary() {
        let text = "é".repeat(TEXT_LIMIT);
        let (cut, truncated) = bounded(&text);
        assert!(truncated);
        assert!(cut.len() <= TEXT_LIMIT);
        assert!(cut.chars().all(|character| character == 'é'));
        assert_eq!(bounded("short"), ("short", false));
    }
}
