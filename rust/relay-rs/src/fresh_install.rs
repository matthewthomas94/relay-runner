//! `relay-rs fresh-install`: `services/fresh_install_cli.py` and
//! `services/fresh_install.py`, Relay Runner's supported reinstall and
//! recoverable state-reset workflow (RR-270), with `verify_update_identity`
//! from `services/app_signing.py`.
//!
//! Normal app replacement treats Application Support as immutable input and
//! proves that registered repositories and Relay state are unchanged. A
//! deliberate reset is a separate, explicit operation: after quiescence
//! confirmation it moves only an allowlisted profile of Relay-owned resources
//! to Trash and writes recovery evidence inside the moved directory.
//! Registered repositories are never edited, removed, or rewritten.
//!
//! Arguments, the `{"ok": true, "result": ...}` / `{"ok": false, "error",
//! "recovery"}` JSON, the recovery journal and the exit statuses are the
//! Python tool's. Known differences:
//!
//! - `capture_evidence` records relay-rs's version as `runtime_version`,
//!   where Python recorded its interpreter's `sys.version`.
//! - The usage line is `relay-runner-fresh-install`'s on one line.
//! - A recovery manifest that is not JSON is reported without Python's
//!   decoder position.
//! - A failure Python would have raised as an uncaught exception prints one
//!   line on stderr and exits 1, without a traceback.

use std::collections::{BTreeMap, HashMap};
use std::fs::{self, File};
use std::io::{self, Write};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use relay_artifacts::paths;
use relay_intents::json::{self, Dict, Value};
use relay_intents::sha256::hex_digest;

use crate::cli::{Opt, Spec, os_error_text};

/// Run states that keep a reset from proving quiescence.
const RESET_ACTIVE_STATES: [&str; 8] = [
    "Claimed",
    "Running",
    "SpikeResultReady",
    "AwaitingReview",
    "Reviewing",
    "MergeConflict",
    "IntegrationBlocked",
    "Succeeded",
];

pub const PROFILE_RELAY_OWNED: &str = "relay-owned";
pub const PROFILE_VOICE_MODELS: &str = "voice-models";
pub const PROFILE_PROVIDER_INTEGRATIONS: &str = "provider-integrations";
/// RR-618: everything Relay Runner writes for this user, so the next launch
/// is a first install. Keeps the Claude and Codex CLIs and their sign-ins.
pub const PROFILE_ALL: &str = "all";
pub const RESET_PROFILES: [&str; 4] = [
    PROFILE_RELAY_OWNED,
    PROFILE_VOICE_MODELS,
    PROFILE_PROVIDER_INTEGRATIONS,
    PROFILE_ALL,
];

const UNRESETTABLE_MACHINE_STATE: [&str; 5] = [
    "TCC permissions",
    "Keychain credentials",
    "notification authorization",
    "Gatekeeper and quarantine decisions",
    "shared dependency caches",
];

const RELAY_TEMPORARY_ARTIFACTS: [&str; 31] = [
    "relay_actions.sock",
    "relay_board_now.txt",
    "relay_board_prev.txt",
    "relay_intent_inbox.sqlite3",
    "relay_orchestrator.port",
    "relay_speech_events.jsonl",
    "relay_terminal_manual_submission.json",
    "relay_terminal_delivery_events.jsonl",
    "relay_tutorial_tts_control.sock",
    "tts_control.sock",
    "tts_debug.log",
    "tts_in.fifo",
    "voice_bridge.cwd",
    "voice_bridge.pid",
    "voice_bridge.provider",
    "voice_bridge.sock",
    "voice_bridge_heartbeat",
    "voice_bridge_heartbeat.pid",
    "voice_bridge_launch.command",
    "voice_bridge_stop_requested",
    "voice_cmd_claimed.json",
    "voice_cmd_manual_ack.json",
    "voice_cmd_ready",
    "voice_cmd_ready.meta",
    "voice_command_authorizations.json",
    "voice_command_state.json",
    "voice_in.fifo",
    "voice_provider_session_id",
    "voice_provider_turns.json",
    "voice_provider_turns_v2.json",
    "voice_state.sock",
];

/// RR-574: the fixed sockets and the port file, which current builds name
/// per account (`relay_actions-501.sock`). The plain names above are what
/// older builds left behind.
const RELAY_PER_USER_TEMPORARY_ARTIFACTS: [&str; 10] = [
    "relay_actions.sock",
    "relay_orchestrator.port",
    "relay_remote.sock",
    "relay_remote_pair.sock",
    "relay_session_control.sock",
    "relay_speech_service.sock",
    "relay_tutorial_tts_control.sock",
    "tts_control.sock",
    "voice_bridge.sock",
    "voice_state.sock",
];

/// RR-618: what the `all` profile leaves, and why.
const ALL_PROFILE_NOT_RESET: [&str; 4] = [
    "Claude and Codex CLIs and their sign-ins",
    "Keychain (Relay Runner stores nothing there)",
    "the Keep Awake power helper registration, which only the app can remove",
    "registered repositories and their files",
];

/// RR-618: the MCP servers Relay registers with Claude and Codex.
const RELAY_MCP_SERVERS: [&str; 5] = [
    "relay-actions",
    "relay-vision",
    "relay-desktop",
    "relay-app",
    "relay-orchestrator",
];

/// RR-618: the name prefixes of Relay's files in the shared temporary
/// folder, and its per-session spool folder there. Only this account's
/// entries are removed.
const RELAY_TEMPORARY_PREFIXES: [&str; 3] = ["relay_", "voice_", "tts_"];
const RELAY_SESSION_SPOOLS: &str = "relay-sessions";

/// RR-618: the `authorized_keys` comment markers Relay Remote owns.
const RELAY_REMOTE_KEY_MARKERS: [&str; 2] = ["relay-remote:", "relay-remote-pair:"];

const ORCHESTRATOR_LAUNCHD_LABEL: &str = "com.relay.orchestrator";
const VOICE_BRIDGE_LAUNCHD_LABEL: &str = "com.relay.voicebridge";

/// Command-line fragments of Relay processes a reset must not run beside:
/// the app, the Python bridge, daemon and TTS worker, and their Rust
/// replacements (the bridge, the speech service and, below, the daemon).
const RELAY_PROCESS_MARKERS: [&str; 6] = [
    "relay-runner",
    "voice_bridge.py",
    "relay-rs bridge",
    "orchestrator.py",
    "tts_worker.py",
    "relay-speech",
];
/// This tool's own command lines, Python's and Rust's; only those in the
/// running process's lineage are exempt.
const INSTALLER_MARKERS: [&str; 3] = [
    "fresh_install_cli.py",
    "relay-runner-fresh-install",
    "relay-rs fresh-install",
];
/// The Rust orchestrator daemon (RR-500), but not relay-orchestrator-mcp.
const RUST_DAEMON_MARKER: &str = "/MacOS/relay-orchestrator";

const SIGNING_TEAM: &str = "QK9K4AQRNH";
const APP_IDENTIFIER: &str = "com.relayrunner.app";

// -- errors ----------------------------------------------------------------------

/// A failed operation.
#[derive(Debug, PartialEq, Eq)]
pub enum Failure {
    /// `FreshInstallError`, or its `FreshInstallInjectedFailure` subclass.
    Refused {
        message: String,
        recovery: String,
        injected: bool,
    },
    /// Anything Python would have raised uncaught (an `OSError`, say).
    Other(String),
}

impl From<io::Error> for Failure {
    fn from(error: io::Error) -> Self {
        Failure::Other(os_error_text(&error, None))
    }
}

type Outcome<T> = Result<T, Failure>;

fn refuse(message: impl Into<String>, recovery: &str) -> Failure {
    Failure::Refused {
        message: message.into(),
        recovery: recovery.to_string(),
        injected: false,
    }
}

fn io_at(path: &Path) -> impl Fn(io::Error) -> Failure + '_ {
    move |error| Failure::Other(os_error_text(&error, Some(path)))
}

// -- path helpers -----------------------------------------------------------------

/// `str(Path(text).expanduser().resolve())`.
fn resolve_user(text: &str) -> Outcome<String> {
    let expanded = paths::expanduser(text)
        .map_err(|error| Failure::Other(format!("RuntimeError: {}", error.message)))?;
    Ok(paths::resolve(&expanded))
}

/// `Path.home()`.
fn home() -> Outcome<String> {
    paths::expanduser("~")
        .map_err(|error| Failure::Other(format!("RuntimeError: {}", error.message)))
}

/// `str(Path(base) / child)`.
fn join(base: &str, child: &str) -> String {
    paths::normalize(&format!("{base}/{child}"))
}

/// `path.exists() or path.is_symlink()`.
fn lexists(path: &str) -> bool {
    fs::symlink_metadata(path).is_ok()
}

fn is_symlink(path: &str) -> bool {
    fs::symlink_metadata(path).is_ok_and(|metadata| metadata.file_type().is_symlink())
}

fn is_dir(path: &str) -> bool {
    fs::metadata(path).is_ok_and(|metadata| metadata.is_dir())
}

fn is_file(path: &str) -> bool {
    fs::metadata(path).is_ok_and(|metadata| metadata.is_file())
}

fn exists(path: &str) -> bool {
    fs::metadata(path).is_ok()
}

fn parent(path: &str) -> String {
    Path::new(path).parent().map_or_else(
        || path.to_string(),
        |parent| parent.to_string_lossy().into_owned(),
    )
}

fn name(path: &str) -> String {
    Path::new(path)
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// `len(Path(path).parts)` for an absolute path.
fn part_count(path: &str) -> usize {
    1 + path.split('/').filter(|part| !part.is_empty()).count()
}

fn is_empty_dir(path: &str) -> Outcome<bool> {
    Ok(fs::read_dir(path)
        .map_err(io_at(Path::new(path)))?
        .next()
        .is_none())
}

fn random_hex() -> String {
    relay_artifacts::store::random_hex()
}

/// `time.strftime("%Y%m%d-%H%M%S", time.gmtime())`.
fn timestamp() -> String {
    let text = crate::support::utc_timestamp(crate::support::now());
    format!(
        "{}{}{}-{}{}{}",
        &text[0..4],
        &text[5..7],
        &text[8..10],
        &text[11..13],
        &text[14..16],
        &text[17..19]
    )
}

// -- manifests --------------------------------------------------------------------

/// One entry of `_tree_manifest`.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Entry {
    File { bytes: u64, sha256: String },
    Symlink { target: String },
}

impl Entry {
    fn value(&self) -> Value {
        let mut entry = Dict::new();
        match self {
            Entry::Symlink { target } => {
                entry.insert("kind", "symlink");
                entry.insert("target", target.as_str());
            }
            Entry::File { bytes, sha256 } => {
                entry.insert("kind", "file");
                entry.insert("bytes", *bytes as i64);
                entry.insert("sha256", sha256.as_str());
            }
        }
        Value::Dict(entry)
    }
}

type Manifest = BTreeMap<String, Entry>;

fn manifest_value(manifest: &Manifest) -> Value {
    let mut value = Dict::new();
    for (path, entry) in manifest {
        value.insert(path, entry.value());
    }
    Value::Dict(value)
}

/// `_json_digest`: SHA-256 of `json.dumps(sort_keys=True,
/// separators=(",", ":"), ensure_ascii=False)`.
fn json_digest(value: &Value) -> String {
    hex_digest(json::dumps_compact_sorted_unicode(value).as_bytes())
}

fn symlink_entry(path: &Path) -> Outcome<Entry> {
    let target = fs::read_link(path).map_err(io_at(path))?;
    Ok(Entry::Symlink {
        target: target.to_string_lossy().into_owned(),
    })
}

fn file_entry(path: &Path) -> Outcome<Entry> {
    let content = fs::read(path).map_err(io_at(path))?;
    Ok(Entry::File {
        bytes: content.len() as u64,
        sha256: hex_digest(&content),
    })
}

/// `_tree_manifest(root)`: every file and symlink below `root`, by relative
/// path, without following symlinks. Directories `os.walk` cannot list are
/// skipped, as it skips them.
fn tree_manifest(root: &Path) -> Outcome<Manifest> {
    fn walk(root: &Path, directory: &Path, manifest: &mut Manifest) -> Outcome<()> {
        let Ok(entries) = fs::read_dir(directory) else {
            return Ok(());
        };
        let mut children: Vec<PathBuf> = entries
            .filter_map(|entry| entry.ok().map(|entry| entry.path()))
            .collect();
        children.sort();
        for child in children {
            let relative = child
                .strip_prefix(root)
                .map(|relative| relative.to_string_lossy().into_owned())
                .unwrap_or_default();
            let Ok(metadata) = fs::symlink_metadata(&child) else {
                continue;
            };
            let file_type = metadata.file_type();
            if file_type.is_symlink() {
                manifest.insert(relative, symlink_entry(&child)?);
            } else if file_type.is_dir() {
                walk(root, &child, manifest)?;
            } else if file_type.is_file() {
                manifest.insert(relative, file_entry(&child)?);
            } else {
                return Err(refuse(
                    format!(
                        "Unsupported special file in managed tree: {}",
                        child.to_string_lossy()
                    ),
                    "Remove/review the special file before install or reset.",
                ));
            }
        }
        Ok(())
    }
    let mut manifest = Manifest::new();
    walk(root, root, &mut manifest)?;
    Ok(manifest)
}

/// `_resource_digest(path)`.
fn resource_digest(path: &str) -> Outcome<Option<String>> {
    let Ok(metadata) = fs::symlink_metadata(path) else {
        return Ok(None);
    };
    let path_ref = Path::new(path);
    let value = if metadata.file_type().is_symlink() {
        symlink_entry(path_ref)?.value()
    } else if is_file(path) {
        file_entry(path_ref)?.value()
    } else if is_dir(path) {
        manifest_value(&tree_manifest(path_ref)?)
    } else {
        return Err(refuse(
            format!("Unsupported special file in managed profile: {path}"),
            "Remove/review the special file before a profile reset.",
        ));
    };
    Ok(Some(json_digest(&value)))
}

/// `_profile_resources`: the named resources each reset profile owns.
fn profile_resources(
    profile: &str,
    state_root: &str,
    home_root: &str,
    temporary_root: &str,
) -> Outcome<Vec<(String, String)>> {
    let in_home = |relative: &str| join(home_root, relative);
    let named = |pairs: &[(&str, &str)]| -> Vec<(String, String)> {
        pairs
            .iter()
            .map(|(name, relative)| (name.to_string(), in_home(relative)))
            .collect()
    };
    match profile {
        PROFILE_RELAY_OWNED => {
            let mut resources = vec![("application-support".to_string(), state_root.to_string())];
            resources.extend(named(&[
                (
                    "preferences",
                    "Library/Preferences/com.relayrunner.app.plist",
                ),
                ("cache", "Library/Caches/com.relayrunner.app"),
                (
                    "orchestrator-launch-agent",
                    "Library/LaunchAgents/com.relay.orchestrator.plist",
                ),
            ]));
            resources.extend(RELAY_TEMPORARY_ARTIFACTS.iter().map(|artifact| {
                (
                    format!("temporary-{artifact}"),
                    join(temporary_root, artifact),
                )
            }));
            // RR-574: this account's sockets and port file carry its uid.
            resources.extend(RELAY_PER_USER_TEMPORARY_ARTIFACTS.iter().map(|artifact| {
                let name = paths::per_user_name(artifact);
                (format!("temporary-{name}"), join(temporary_root, &name))
            }));
            Ok(resources)
        }
        PROFILE_VOICE_MODELS => Ok(named(&[
            ("kokoro-model", ".local/share/kokoro/kokoro-v1.0.onnx"),
            ("kokoro-voices", ".local/share/kokoro/voices-v1.0.bin"),
        ])),
        PROFILE_PROVIDER_INTEGRATIONS => Ok(named(&[
            ("codex-relay-bridge-skill", ".codex/skills/relay-bridge"),
            ("codex-relay-stop-skill", ".codex/skills/relay-stop"),
            ("codex-relay-dispatch-skill", ".codex/skills/relay-dispatch"),
            ("codex-relay-workflow-skill", ".codex/skills/relay-workflow"),
            ("claude-relay-bridge-skill", ".claude/skills/relay-bridge"),
            ("claude-relay-stop-skill", ".claude/skills/relay-stop"),
            (
                "claude-relay-dispatch-skill",
                ".claude/skills/relay-dispatch",
            ),
            (
                "claude-relay-workflow-skill",
                ".claude/skills/relay-workflow",
            ),
            // Legacy Claude command files from before the move to skills.
            (
                "claude-relay-bridge-command",
                ".claude/commands/relay-bridge.md",
            ),
            (
                "claude-relay-stop-command",
                ".claude/commands/relay-stop.md",
            ),
            (
                "claude-relay-dispatch-command",
                ".claude/commands/relay-dispatch.md",
            ),
            (
                "claude-relay-workflow-command",
                ".claude/commands/relay-workflow.md",
            ),
        ])),
        // RR-618: the three profiles together. `all_profile_removals` adds
        // what it deletes rather than moves to Trash.
        PROFILE_ALL => {
            let mut resources = Vec::new();
            for profile in [
                PROFILE_RELAY_OWNED,
                PROFILE_VOICE_MODELS,
                PROFILE_PROVIDER_INTEGRATIONS,
            ] {
                resources.extend(profile_resources(
                    profile,
                    state_root,
                    home_root,
                    temporary_root,
                )?);
            }
            Ok(resources)
        }
        _ => Err(refuse(
            format!("Unknown reset profile: {profile}"),
            "Choose relay-owned, voice-models, provider-integrations, or all.",
        )),
    }
}

/// RR-618: what the `all` profile deletes beyond the three profiles' Trash
/// moves: model and web caches, legacy commands, and this account's Relay
/// files in the temporary folder. `moved` holds the paths already listed.
fn all_profile_removals(
    home_root: &str,
    temporary_root: &str,
    moved: &[(String, String)],
) -> Vec<(String, String)> {
    let mut removals: Vec<(String, String)> = [
        (
            "fluidaudio-models",
            "Library/Application Support/FluidAudio",
        ),
        (
            "kokoro-model-download",
            ".local/share/kokoro/kokoro-v1.0.onnx.download",
        ),
        (
            "kokoro-voices-download",
            ".local/share/kokoro/voices-v1.0.bin.download",
        ),
        ("http-storage", "Library/HTTPStorages/com.relayrunner.app"),
        (
            "http-cookies",
            "Library/HTTPStorages/com.relayrunner.app.binarycookies",
        ),
        (
            "saved-application-state",
            "Library/Saved Application State/com.relayrunner.app.savedState",
        ),
        ("webkit-data", "Library/WebKit/com.relayrunner.app"),
        (
            "claude-relay-link-project-command",
            ".claude/commands/relay-link-project.md",
        ),
        (
            "claude-relay-orchestrate-command",
            ".claude/commands/relay-orchestrate.md",
        ),
    ]
    .iter()
    .map(|(name, relative)| (name.to_string(), join(home_root, relative)))
    .collect();
    // SAFETY: getuid cannot fail.
    let uid = unsafe { libc::getuid() };
    let mut temporary: Vec<String> = fs::read_dir(temporary_root)
        .map(|entries| {
            entries
                .filter_map(|entry| entry.ok())
                .filter(|entry| {
                    let name = entry.file_name().to_string_lossy().into_owned();
                    (name == RELAY_SESSION_SPOOLS
                        || RELAY_TEMPORARY_PREFIXES
                            .iter()
                            .any(|prefix| name.starts_with(prefix)))
                        && fs::symlink_metadata(entry.path())
                            .is_ok_and(|metadata| metadata.uid() == uid)
                })
                .map(|entry| entry.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    temporary.sort();
    for name in temporary {
        let path = join(temporary_root, &name);
        if !moved.iter().any(|(_, listed)| *listed == path) {
            removals.push((format!("temporary-{name}"), path));
        }
    }
    removals
}

/// RR-618: a shared file the `all` profile edits to remove only Relay's part.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SharedFile {
    ClaudeConfig,
    CodexConfig,
    AuthorizedKeys,
}

impl SharedFile {
    const ALL: [SharedFile; 3] = [
        SharedFile::ClaudeConfig,
        SharedFile::CodexConfig,
        SharedFile::AuthorizedKeys,
    ];

    fn name(self) -> &'static str {
        match self {
            SharedFile::ClaudeConfig => "claude-relay-mcp-servers",
            SharedFile::CodexConfig => "codex-relay-mcp-servers",
            SharedFile::AuthorizedKeys => "relay-remote-authorized-keys",
        }
    }

    fn path(self, home_root: &str) -> String {
        join(
            home_root,
            match self {
                SharedFile::ClaudeConfig => ".claude.json",
                SharedFile::CodexConfig => ".codex/config.toml",
                SharedFile::AuthorizedKeys => ".ssh/authorized_keys",
            },
        )
    }

    /// The file without Relay's part, or None when it has none.
    fn edited(self, text: &str, state_root: &str) -> Option<String> {
        match self {
            SharedFile::ClaudeConfig => without_relay_claude_entries(text, state_root),
            SharedFile::CodexConfig => without_relay_codex_servers(text),
            SharedFile::AuthorizedKeys => without_relay_remote_keys(text),
        }
    }
}

/// `~/.claude.json` without Relay's user-scope MCP servers and the folder
/// trust Relay recorded for its own state folder (general-tasks and worker
/// worktrees). None when there is nothing of Relay's, or it is not JSON.
fn without_relay_claude_entries(text: &str, state_root: &str) -> Option<String> {
    let Some(Value::Dict(mut root)) = json::parse(text) else {
        return None;
    };
    let mut changed = false;
    if let Some(Value::Dict(servers)) = root.get("mcpServers") {
        let mut servers = servers.clone();
        for server in RELAY_MCP_SERVERS {
            changed |= servers.remove(server).is_some();
        }
        root.insert("mcpServers", Value::Dict(servers));
    }
    if let Some(Value::Dict(projects)) = root.get("projects") {
        let mut kept = Dict::new();
        for (directory, entry) in projects.iter() {
            if directory == state_root || directory.starts_with(&format!("{state_root}/")) {
                changed = true;
            } else {
                kept.insert(directory, entry.clone());
            }
        }
        root.insert("projects", Value::Dict(kept));
    }
    changed.then(|| relay_artifacts::history::dumps_indent(&Value::Dict(root)) + "\n")
}

/// The Relay server a Codex `[mcp_servers.<name>...]` table header names.
fn codex_relay_server_table(line: &str) -> Option<bool> {
    let header = line.trim();
    if !header.starts_with('[') {
        return None;
    }
    let inner = header.trim_start_matches('[');
    let inner = inner.split(']').next().unwrap_or_default().replace(' ', "");
    let Some(rest) = inner.strip_prefix("mcp_servers.") else {
        return Some(false);
    };
    let server = match rest.strip_prefix('"') {
        Some(quoted) => quoted.split('"').next().unwrap_or_default(),
        None => rest.split('.').next().unwrap_or_default(),
    };
    Some(RELAY_MCP_SERVERS.contains(&server))
}

/// `~/.codex/config.toml` without Relay's `[mcp_servers.relay-*]` tables and
/// their sub-tables; every other line is kept byte for byte.
fn without_relay_codex_servers(text: &str) -> Option<String> {
    let mut kept = String::new();
    let mut skipping = false;
    let mut changed = false;
    for line in text.split_inclusive('\n') {
        if let Some(relay) = codex_relay_server_table(line) {
            skipping = relay;
        }
        if skipping {
            changed = true;
        } else {
            kept.push_str(line);
        }
    }
    changed.then_some(kept)
}

/// `authorized_keys` without the lines Relay Remote owns: those whose
/// comment, the last field, carries one of its markers.
fn without_relay_remote_keys(text: &str) -> Option<String> {
    let mut kept = String::new();
    let mut changed = false;
    for line in text.split_inclusive('\n') {
        let comment = line.split_whitespace().last().unwrap_or_default();
        if RELAY_REMOTE_KEY_MARKERS
            .iter()
            .any(|marker| comment.starts_with(marker))
        {
            changed = true;
        } else {
            kept.push_str(line);
        }
    }
    changed.then_some(kept)
}

/// Whether `path` is a socket, FIFO or device, which the Trash cannot hold.
fn is_special(path: &str) -> bool {
    fs::symlink_metadata(path).is_ok_and(|metadata| {
        let kind = metadata.file_type();
        !kind.is_file() && !kind.is_dir() && !kind.is_symlink()
    })
}

/// Removes a file, link or folder without following links.
fn remove_any(path: &str) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.is_dir() => fs::remove_dir_all(path),
        Ok(_) => fs::remove_file(path),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error),
    }
}

/// `_write_json_atomic`: sorted, indented JSON through a private temporary
/// file, fsynced with its directory.
fn write_json_atomic(path: &str, value: &Value) -> io::Result<()> {
    let temporary = format!("{path}.{}.tmp", random_hex());
    let written = (|| -> io::Result<()> {
        let mut file = File::create(&temporary)?;
        file.write_all(relay_artifacts::rollout::dumps_indent_sorted(value).as_bytes())?;
        file.write_all(b"\n")?;
        file.flush()?;
        file.sync_all()?;
        fs::set_permissions(&temporary, fs::Permissions::from_mode(0o600))?;
        fs::rename(&temporary, path)?;
        File::open(parent(path))?.sync_all()
    })();
    if written.is_err() && is_file(&temporary) && !is_symlink(&temporary) {
        let _ = fs::remove_file(&temporary);
    }
    written
}

// -- repositories ------------------------------------------------------------------

/// `_repository_snapshot`: the repository's refs, index, status and
/// `.orchestrator/` tree, hashed.
/// RR-618: replaces a shared file's content through a temporary file in its
/// folder, keeping its permissions.
fn write_preserving_mode(path: &str, content: &str) -> io::Result<()> {
    let mode = fs::metadata(path)?.permissions().mode();
    let temporary = join(
        &parent(path),
        &format!(".{}.relay-reset-{}", name(path), random_hex()),
    );
    let written = (|| {
        let mut file = File::create(&temporary)?;
        file.write_all(content.as_bytes())?;
        file.sync_all()?;
        fs::set_permissions(&temporary, fs::Permissions::from_mode(mode))?;
        fs::rename(&temporary, path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    written
}

fn repository_snapshot(repo: &str, project_id: &Value) -> Outcome<Dict> {
    let git = |arguments: &[&str], allowed: &[i32]| -> Outcome<Vec<u8>> {
        let output = relay_artifacts::git::command()
            .map_err(io_at(Path::new("git")))?
            .arg("-C")
            .arg(repo)
            .args(arguments)
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("LC_ALL", "C")
            .stdin(Stdio::inherit())
            .output()
            .map_err(io_at(Path::new("git")))?;
        if !output
            .status
            .code()
            .is_some_and(|code| allowed.contains(&code))
        {
            return Err(refuse(
                format!(
                    "Could not snapshot registered repository {repo}: git {} failed",
                    arguments.join(" ")
                ),
                "Restore repository access before reinstall/reset.",
            ));
        }
        Ok(output.stdout)
    };
    let text = |bytes: Vec<u8>| json::py_strip(&String::from_utf8_lossy(&bytes)).to_string();
    let head = text(git(&["rev-parse", "--verify", "HEAD"], &[0, 128])?);
    let head_ref = if head.is_empty() {
        Value::from(text(git(&["symbolic-ref", "--quiet", "HEAD"], &[0])?))
    } else {
        Value::Null
    };
    let refs = git(
        &["for-each-ref", "--format=%(refname)%00%(objectname)"],
        &[0],
    )?;
    let status = git(
        &["status", "--porcelain=v1", "-z", "--untracked-files=all"],
        &[0],
    )?;
    let index = git(&["ls-files", "--stage", "-z"], &[0])?;
    let orchestrator_path = join(repo, ".orchestrator");
    let orchestrator = if is_dir(&orchestrator_path) {
        tree_manifest(Path::new(&orchestrator_path))?
    } else {
        Manifest::new()
    };
    let mut snapshot = Dict::new();
    snapshot.insert("project_id", project_id.clone());
    snapshot.insert("repo_path", repo);
    snapshot.insert("available", true);
    snapshot.insert(
        "head",
        if head.is_empty() {
            Value::Null
        } else {
            Value::from(head)
        },
    );
    snapshot.insert("head_ref", head_ref);
    snapshot.insert("refs_sha256", hex_digest(&refs));
    snapshot.insert("status_sha256", hex_digest(&status));
    snapshot.insert("index_sha256", hex_digest(&index));
    snapshot.insert(
        "orchestrator_sha256",
        json_digest(&manifest_value(&orchestrator)),
    );
    Ok(snapshot)
}

/// `_verify_repository_snapshots`.
fn verify_repository_snapshots(snapshots: &[Value]) -> Outcome<()> {
    for expected in snapshots {
        let Value::Dict(expected) = expected else {
            return Err(Failure::Other(
                "AttributeError: a repository snapshot is not an object".to_string(),
            ));
        };
        if !expected.get("available").is_some_and(Value::truthy) {
            continue;
        }
        let repo_path = expected
            .get("repo_path")
            .filter(|value| value.truthy())
            .map(Value::py_str)
            .unwrap_or_default();
        let repo = paths::resolve(&repo_path);
        let project_id = expected.get("project_id").cloned().unwrap_or(Value::Null);
        let actual = repository_snapshot(&repo, &project_id)?;
        if !json::py_eq(&Value::Dict(actual), &Value::Dict(expected.clone())) {
            return Err(refuse(
                format!("Registered repository changed during app-state operation: {repo}"),
                "Stop and restore/reconcile the repository from the recorded snapshot.",
            ));
        }
    }
    Ok(())
}

// -- app signing --------------------------------------------------------------------

/// `app_signing.developer_id_requirement`.
fn developer_id_requirement(identifier: &str) -> String {
    format!(
        "identifier \"{identifier}\" and anchor apple generic \
         and certificate 1[field.1.2.840.113635.100.6.2.6] \
         and certificate leaf[field.1.2.840.113635.100.6.1.13] \
         and certificate leaf[subject.OU] = \"{SIGNING_TEAM}\""
    )
}

fn codesign(arguments: &[&str], target: &str) -> Outcome<std::process::Output> {
    Command::new("/usr/bin/codesign")
        .args(arguments)
        .arg(target)
        .stdin(Stdio::inherit())
        .output()
        .map_err(io_at(Path::new("/usr/bin/codesign")))
}

/// `app_signing.verify_update_identity(source, installed)`: the source must
/// carry Relay Runner's Developer ID signature and satisfy the installed
/// app's designated requirement. A refusal is reported with the rebuild
/// recovery, as `preview_reinstall` reports `AppSigningError`.
fn verify_update_identity(source: &Path, installed: &Path) -> Outcome<()> {
    let signing = |message: String| {
        refuse(
            message,
            "Rebuild with Relay Runner's Developer ID certificate, then repeat preflight.",
        )
    };
    let source = source.to_string_lossy();
    let release = format!("={}", developer_id_requirement(APP_IDENTIFIER));
    let result = codesign(
        &[
            "--verify",
            "--deep",
            "--strict",
            "--test-requirement",
            &release,
        ],
        &source,
    )?;
    if !result.status.success() {
        return Err(signing(format!(
            "App does not have Relay Runner's valid Developer ID signature; \
             replacing the installed app would risk losing macOS permissions. {}",
            json::py_strip(&String::from_utf8_lossy(&result.stderr))
        )));
    }
    let installed_text = installed.to_string_lossy();
    if !exists(&installed_text) {
        return Ok(());
    }
    let previous = codesign(
        &["--display", "--requirements", "-", "--verbose=2"],
        &installed_text,
    )?;
    let details = format!(
        "{}\n{}",
        String::from_utf8_lossy(&previous.stdout),
        String::from_utf8_lossy(&previous.stderr)
    );
    if !previous.status.success() {
        return Err(signing(
            "Cannot read the installed app's signing identity; keeping it in place.".to_string(),
        ));
    }
    if details.contains("Signature=adhoc") {
        // Moving from an old ad-hoc build to Developer ID is a one-time
        // repair. Its hash-based grants cannot transfer, but subsequent
        // builds are stable.
        eprintln!("Previous app was ad-hoc signed; macOS may require one final permission grant.");
        return Ok(());
    }
    let requirement = details
        .lines()
        .find_map(|line| line.strip_prefix("designated => "))
        .unwrap_or_default();
    if requirement.is_empty() {
        return Err(signing(
            "Installed app has no designated requirement; keeping it in place.".to_string(),
        ));
    }
    let requirement = format!("={requirement}");
    let compatible = codesign(
        &["--verify", "--strict", "--test-requirement", &requirement],
        &source,
    )?;
    if !compatible.status.success() {
        return Err(signing(
            "Update changes the installed app's permission identity; keeping it in place."
                .to_string(),
        ));
    }
    Ok(())
}

// -- results ----------------------------------------------------------------------

/// `FreshInstallPreview`.
#[derive(Clone, Debug, Default)]
pub struct Preview {
    pub action: &'static str,
    pub state_root: String,
    pub state_manifest_sha256: String,
    pub state_files: usize,
    pub registered_repositories: Vec<Dict>,
    pub active_run_ids: Vec<i64>,
    pub source_app: Option<String>,
    pub destination_app: Option<String>,
    pub profile: Option<String>,
    pub reset_resources: Vec<Dict>,
    pub machine_state_not_reset: Vec<&'static str>,
}

impl Preview {
    /// `dataclasses.asdict(preview)`.
    pub fn as_value(&self) -> Value {
        let mut value = Dict::new();
        value.insert("action", self.action);
        value.insert("state_root", self.state_root.as_str());
        value.insert("state_manifest_sha256", self.state_manifest_sha256.as_str());
        value.insert("state_files", self.state_files as i64);
        value.insert(
            "registered_repositories",
            Value::List(
                self.registered_repositories
                    .iter()
                    .cloned()
                    .map(Value::Dict)
                    .collect(),
            ),
        );
        value.insert(
            "active_run_ids",
            Value::List(
                self.active_run_ids
                    .iter()
                    .map(|id| Value::Int(*id))
                    .collect(),
            ),
        );
        value.insert("source_app", self.source_app.clone());
        value.insert("destination_app", self.destination_app.clone());
        value.insert("profile", self.profile.clone());
        value.insert(
            "reset_resources",
            Value::List(
                self.reset_resources
                    .iter()
                    .cloned()
                    .map(Value::Dict)
                    .collect(),
            ),
        );
        value.insert(
            "machine_state_not_reset",
            Value::List(
                self.machine_state_not_reset
                    .iter()
                    .map(|item| Value::from(*item))
                    .collect(),
            ),
        );
        Value::Dict(value)
    }
}

/// `FreshInstallResult`.
#[derive(Clone, Debug, Default)]
pub struct Completed {
    pub action: &'static str,
    pub state_preserved: bool,
    pub repositories_preserved: bool,
    pub destination_app: Option<String>,
    pub recovery_manifest: Option<String>,
    pub trashed_state: Option<String>,
    pub replaced_app_backup: Option<String>,
    pub profile: Option<String>,
    pub evidence_path: Option<String>,
}

impl Completed {
    fn new(action: &'static str) -> Self {
        Self {
            action,
            state_preserved: true,
            repositories_preserved: true,
            ..Self::default()
        }
    }

    /// `dataclasses.asdict(result)`.
    pub fn as_value(&self) -> Value {
        let mut value = Dict::new();
        value.insert("action", self.action);
        value.insert("state_preserved", self.state_preserved);
        value.insert("repositories_preserved", self.repositories_preserved);
        value.insert("destination_app", self.destination_app.clone());
        value.insert("recovery_manifest", self.recovery_manifest.clone());
        value.insert("trashed_state", self.trashed_state.clone());
        value.insert("replaced_app_backup", self.replaced_app_backup.clone());
        value.insert("profile", self.profile.clone());
        value.insert("evidence_path", self.evidence_path.clone());
        Value::Dict(value)
    }
}

// -- processes ------------------------------------------------------------------------

/// The Relay processes in a `ps -axo pid=,ppid=,command=` listing, as
/// "pid parent command", except this tool's own command lines in `own_pid`'s
/// lineage.
fn relay_processes_in(listing: &str, own_pid: i64) -> Outcome<Vec<String>> {
    let unreadable = || {
        refuse(
            "Cannot inspect Relay processes; refusing to move reset-profile state.",
            "Restore process inspection access before retrying the profile reset.",
        )
    };
    let mut order: Vec<i64> = Vec::new();
    let mut processes: HashMap<i64, (i64, String)> = HashMap::new();
    for line in listing.lines() {
        let line = json::py_strip(line);
        if line.is_empty() {
            continue;
        }
        let mut fields = line.splitn(2, char::is_whitespace);
        let pid_text = fields.next().unwrap_or_default();
        let rest = json::py_strip(fields.next().unwrap_or_default());
        let mut fields = rest.splitn(2, char::is_whitespace);
        let parent_text = fields.next().unwrap_or_default();
        let command = json::py_strip(fields.next().unwrap_or_default());
        if parent_text.is_empty() || command.is_empty() {
            return Err(unreadable());
        }
        let (Some(pid), Some(parent)) = (
            json::py_int_from_str(pid_text),
            json::py_int_from_str(parent_text),
        ) else {
            return Err(unreadable());
        };
        if processes
            .insert(pid, (parent, command.to_string()))
            .is_none()
        {
            order.push(pid);
        }
    }
    let mut lineage = vec![own_pid];
    let mut parent = processes.get(&own_pid).map(|(parent, _)| *parent);
    while let Some(next) = parent.filter(|next| !lineage.contains(next)) {
        lineage.push(next);
        parent = processes.get(&next).map(|(parent, _)| *parent);
    }
    let is_rust_daemon = |command: &str| {
        command
            .match_indices(RUST_DAEMON_MARKER)
            .any(|(start, marker)| {
                command[start + marker.len()..]
                    .chars()
                    .next()
                    .is_none_or(char::is_whitespace)
            })
    };
    Ok(order
        .into_iter()
        .filter_map(|pid| {
            let (parent, command) = &processes[&pid];
            let relay = RELAY_PROCESS_MARKERS
                .iter()
                .any(|marker| command.contains(marker))
                || is_rust_daemon(command);
            let own = lineage.contains(&pid)
                && INSTALLER_MARKERS
                    .iter()
                    .any(|marker| command.contains(marker));
            (relay && !own).then(|| format!("{pid} {parent} {command}"))
        })
        .collect())
}

/// The default process detector: `ps` for every Relay process.
fn active_relay_processes() -> Outcome<Vec<String>> {
    let output = Command::new("ps")
        .args(["-axo", "pid=,ppid=,command="])
        .stdin(Stdio::inherit())
        .stderr(Stdio::null())
        .output()
        .map_err(|error| {
            refuse(
                format!(
                    "Cannot inspect Relay processes: {}",
                    os_error_text(&error, Some(Path::new("ps")))
                ),
                "Restore process inspection access before retrying the profile reset.",
            )
        })?;
    if !output.status.success() {
        return Err(refuse(
            "Cannot inspect Relay processes; refusing to move reset-profile state.",
            "Restore process inspection access before retrying the profile reset.",
        ));
    }
    relay_processes_in(
        &String::from_utf8_lossy(&output.stdout),
        i64::from(std::process::id()),
    )
}

// -- the coordinator ------------------------------------------------------------------

pub type ProcessDetector = Box<dyn Fn() -> Vec<String>>;
pub type FailureInjector = Box<dyn Fn(&str) -> Result<(), String>>;
pub type IdentityCheck = Box<dyn Fn(&Path, &Path) -> Outcome<()>>;
/// RR-618: runs one system command (launchctl, defaults, tccutil) and
/// returns its standard output, or why it failed.
pub type CommandRunner = Box<dyn Fn(&[String]) -> Result<String, String>>;

/// The default command runner.
fn run_command(argv: &[String]) -> Result<String, String> {
    let output = Command::new(&argv[0])
        .args(&argv[1..])
        .stdin(Stdio::null())
        .output()
        .map_err(|error| os_error_text(&error, Some(Path::new(&argv[0]))))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).into_owned())
    } else {
        let detail = String::from_utf8_lossy(&output.stderr);
        Err(format!(
            "{} exited {}: {}",
            argv[0],
            output.status,
            detail.trim()
        ))
    }
}

/// Where the coordinator works; every path is expanded and resolved.
pub struct Roots {
    pub state_root: String,
    pub trash_root: Option<String>,
    pub home_root: Option<String>,
    pub temporary_root: String,
}

/// `FreshInstallCoordinator`.
pub struct Coordinator {
    pub state_root: String,
    pub trash_root: String,
    pub home_root: String,
    pub temporary_root: String,
    pub active_process_detector: Option<ProcessDetector>,
    pub failure_injector: Option<FailureInjector>,
    /// `verify_update_identity`; tests replace it, since their bundles are
    /// not signed.
    pub identity_check: Option<IdentityCheck>,
    /// RR-618: the `all` profile's launchctl, defaults and tccutil calls;
    /// tests replace it so they never touch the real launchd or TCC.
    pub command_runner: Option<CommandRunner>,
    /// RR-618: the defaults domain and bundle id the `all` profile resets.
    pub defaults_domain: String,
    pub bundle_identifier: String,
    /// RR-618: how long the `all` profile waits for Relay processes to end
    /// after stopping its launchd jobs.
    pub process_wait: std::time::Duration,
}

/// `restore_profile`/`restore_reset`'s keyword arguments.
pub struct RestoreOptions {
    pub execute: bool,
    pub confirm_daemon_stopped: bool,
    pub confirm_profile: Option<String>,
    pub state_root: Option<String>,
    pub home_root: Option<String>,
    pub temporary_root: String,
    pub trash_root: Option<String>,
}

impl Coordinator {
    pub fn new(roots: Roots) -> Outcome<Self> {
        let trash_root = match &roots.trash_root {
            Some(trash) => resolve_user(trash)?,
            None => paths::resolve(&join(&home()?, ".Trash")),
        };
        let home_root = match &roots.home_root {
            Some(home_root) => resolve_user(home_root)?,
            None => paths::resolve(&home()?),
        };
        let coordinator = Self {
            state_root: resolve_user(&roots.state_root)?,
            trash_root,
            home_root,
            temporary_root: resolve_user(&roots.temporary_root)?,
            active_process_detector: None,
            failure_injector: None,
            identity_check: None,
            command_runner: None,
            defaults_domain: APP_IDENTIFIER.to_string(),
            bundle_identifier: APP_IDENTIFIER.to_string(),
            process_wait: std::time::Duration::from_secs(10),
        };
        coordinator.validate_owned_state_root()?;
        Ok(coordinator)
    }

    fn validate_owned_state_root(&self) -> Outcome<()> {
        let forbidden = [
            "/".to_string(),
            paths::resolve(&home()?),
            self.trash_root.clone(),
        ];
        if forbidden.contains(&self.state_root) || part_count(&self.state_root) < 3 {
            return Err(refuse(
                format!("Refusing unsafe Relay state root: {}", self.state_root),
                "Use the exact Relay-owned Application Support directory.",
            ));
        }
        if name(&self.state_root) != "relay-runner" {
            return Err(refuse(
                format!("State root is not Relay-owned by name: {}", self.state_root),
                "Use .../Application Support/relay-runner (or an equivalent test fixture name).",
            ));
        }
        Ok(())
    }

    fn inject(&self, stage: &str) -> Outcome<()> {
        let Some(injector) = &self.failure_injector else {
            return Ok(());
        };
        injector(stage).map_err(|error| Failure::Refused {
            message: format!("Injected fresh-install interruption at {stage}: {error}"),
            recovery: "Use the recorded app/state backup; never modify registered repositories."
                .to_string(),
            injected: true,
        })
    }

    fn state_manifest(&self) -> Outcome<Manifest> {
        if !exists(&self.state_root) {
            return Ok(Manifest::new());
        }
        if is_symlink(&self.state_root) || !is_dir(&self.state_root) {
            return Err(refuse(
                "Relay state root is not a normal directory.",
                "Repair the owned state path before reinstall/reset.",
            ));
        }
        tree_manifest(Path::new(&self.state_root))
    }

    fn profile_resources(&self, profile: &str) -> Outcome<Vec<(String, String)>> {
        profile_resources(
            profile,
            &self.state_root,
            &self.home_root,
            &self.temporary_root,
        )
    }

    fn active_relay_processes(&self) -> Outcome<Vec<String>> {
        match &self.active_process_detector {
            Some(detector) => Ok(detector()),
            None => active_relay_processes(),
        }
    }

    /// `_registered_repository_snapshots`: one snapshot per project in
    /// `projects/registry-v2.json` with a resolved path.
    fn registered_repository_snapshots(&self) -> Outcome<Vec<Dict>> {
        let registry = join(&self.state_root, "projects/registry-v2.json");
        let Some(Value::Dict(document)) = fs::read(&registry)
            .ok()
            .and_then(|bytes| json::parse_bytes(&bytes))
        else {
            return Ok(Vec::new());
        };
        let projects = document
            .get("projects")
            .and_then(Value::as_list)
            .unwrap_or_default();
        let mut result = Vec::new();
        for record in projects {
            let Value::Dict(record) = record else {
                continue;
            };
            let raw = record
                .get("last_resolved_path")
                .filter(|value| value.truthy())
                .map(Value::py_str)
                .unwrap_or_default();
            let raw = json::py_strip(&raw);
            if raw.is_empty() {
                continue;
            }
            let repo = resolve_user(raw)?;
            let project_id = record.get("project_id").cloned().unwrap_or(Value::Null);
            if !is_dir(&repo) {
                let mut missing = Dict::new();
                missing.insert("project_id", project_id);
                missing.insert("repo_path", repo);
                missing.insert("available", false);
                result.push(missing);
                continue;
            }
            result.push(repository_snapshot(&repo, &project_id)?);
        }
        Ok(result)
    }

    /// `_active_run_ids`: runs whose state blocks a reset.
    fn active_run_ids(&self) -> Outcome<Vec<i64>> {
        let mut path = join(&self.state_root, "runs.db");
        if !exists(&path) {
            path = join(&self.state_root, "orchestrator/runs.db");
        }
        if !exists(&path) {
            return Ok(Vec::new());
        }
        let rows =
            (|| -> rusqlite::Result<Vec<(rusqlite::types::Value, rusqlite::types::Value)>> {
                let connection = rusqlite::Connection::open_with_flags(
                    format!("file:{path}?mode=ro"),
                    rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY
                        | rusqlite::OpenFlags::SQLITE_OPEN_URI,
                )?;
                let mut statement = connection.prepare("SELECT id, state FROM runs ORDER BY id")?;
                statement
                    .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
                    .collect()
            })()
            .map_err(|error| {
                let message = match &error {
                    rusqlite::Error::SqliteFailure(_, Some(message)) => message.clone(),
                    other => other.to_string(),
                };
                refuse(
                    format!("Runs ledger cannot prove reset quiescence: {message}"),
                    "Repair/restore runs.db before deliberate state reset.",
                )
            })?;
        let mut ids = Vec::new();
        for (id, state) in rows {
            let rusqlite::types::Value::Text(state) = state else {
                continue;
            };
            if !RESET_ACTIVE_STATES.contains(&state.as_str()) {
                continue;
            }
            match id {
                rusqlite::types::Value::Integer(id) => ids.push(id),
                rusqlite::types::Value::Real(id) => ids.push(id as i64),
                _ => {
                    return Err(Failure::Other(
                        "ValueError: a run id is not a number".to_string(),
                    ));
                }
            }
        }
        Ok(ids)
    }

    fn verify_repositories(snapshots: &[Dict]) -> Outcome<()> {
        let values: Vec<Value> = snapshots.iter().cloned().map(Value::Dict).collect();
        verify_repository_snapshots(&values)
    }

    fn validate_app_bundle(path: &str) -> Outcome<()> {
        let bundle_name = name(path);
        let suffix_is_app = bundle_name.len() > ".app".len() && bundle_name.ends_with(".app");
        if is_symlink(path) || !is_dir(path) || !suffix_is_app {
            return Err(refuse(
                format!("Reviewed source is not a normal .app bundle: {path}"),
                "Build or select a verified Relay Runner.app bundle.",
            ));
        }
        if !is_file(&join(path, "Contents/Info.plist")) {
            return Err(refuse(
                "Source app bundle has no Contents/Info.plist.",
                "Rebuild the complete app bundle before install.",
            ));
        }
        Ok(())
    }

    pub fn preview_reinstall(&self, source_app: &str, destination_app: &str) -> Outcome<Preview> {
        let source = resolve_user(source_app)?;
        let destination = resolve_user(destination_app)?;
        Self::validate_app_bundle(&source)?;
        match &self.identity_check {
            Some(check) => check(Path::new(&source), Path::new(&destination))?,
            None => verify_update_identity(Path::new(&source), Path::new(&destination))?,
        }
        let state = self.state_manifest()?;
        Ok(Preview {
            action: "reinstall",
            state_root: self.state_root.clone(),
            state_manifest_sha256: json_digest(&manifest_value(&state)),
            state_files: state.len(),
            registered_repositories: self.registered_repository_snapshots()?,
            active_run_ids: self.active_run_ids()?,
            source_app: Some(source),
            destination_app: Some(destination),
            ..Preview::default()
        })
    }

    pub fn reinstall(
        &self,
        source_app: &str,
        destination_app: &str,
        execute: bool,
    ) -> Outcome<Completed> {
        if !execute {
            return Err(refuse(
                "Reinstall execution was not explicitly confirmed.",
                "Review preview_reinstall output, then rerun with --execute.",
            ));
        }
        let preview = self.preview_reinstall(source_app, destination_app)?;
        let state_before = self.state_manifest()?;
        let repositories_before = preview.registered_repositories.clone();
        let source = preview.source_app.clone().unwrap_or_default();
        let destination = preview.destination_app.clone().unwrap_or_default();
        let destination_parent = parent(&destination);
        fs::create_dir_all(&destination_parent).map_err(io_at(Path::new(&destination_parent)))?;
        let temporary = join(
            &destination_parent,
            &format!(".{}.relay-install-{}", name(&destination), random_hex()),
        );
        let mut backup: Option<String> = None;
        let attempt = (|| -> Outcome<()> {
            copy_tree(Path::new(&source), Path::new(&temporary))?;
            if tree_manifest(Path::new(&temporary))? != tree_manifest(Path::new(&source))? {
                return Err(refuse(
                    "Copied app bundle failed byte-level verification.",
                    "Keep the installed app unchanged and rebuild a valid source bundle.",
                ));
            }
            self.inject("before_app_replacement")?;
            if lexists(&destination) {
                fs::create_dir_all(&self.trash_root).map_err(io_at(Path::new(&self.trash_root)))?;
                let moved = join(
                    &self.trash_root,
                    &format!(
                        "Relay Runner.app-before-reinstall-{}-{}",
                        timestamp(),
                        &random_hex()[..8]
                    ),
                );
                fs::rename(&destination, &moved).map_err(io_at(Path::new(&destination)))?;
                backup = Some(moved);
            }
            fs::rename(&temporary, &destination).map_err(io_at(Path::new(&temporary)))?;
            self.inject("after_app_replacement")?;
            if tree_manifest(Path::new(&destination))? != tree_manifest(Path::new(&source))? {
                return Err(refuse(
                    "Installed app bundle differs from the reviewed source bundle.",
                    "Restore the recoverable prior app and retry the install.",
                ));
            }
            self.verify_preserved(&state_before, &repositories_before)
        })();
        if let Err(failure) = attempt {
            if is_dir(&temporary) && !is_symlink(&temporary) {
                fs::remove_dir_all(&temporary)?;
            }
            if let Some(backup) = backup.as_deref().filter(|backup| exists(backup)) {
                if lexists(&destination) {
                    let failed = join(
                        &self.trash_root,
                        &format!(
                            "Relay Runner.app-failed-reinstall-{}-{}",
                            timestamp(),
                            &random_hex()[..8]
                        ),
                    );
                    fs::rename(&destination, failed)?;
                }
                fs::rename(backup, &destination)?;
            }
            return Err(failure);
        }
        Ok(Completed {
            destination_app: Some(destination),
            replaced_app_backup: backup,
            ..Completed::new("reinstall")
        })
    }

    fn verify_preserved(
        &self,
        state_before: &Manifest,
        repositories_before: &[Dict],
    ) -> Outcome<()> {
        if &self.state_manifest()? != state_before {
            return Err(refuse(
                "Normal reinstall changed Relay Application Support.",
                "Restore the state backup and reject this install artifact.",
            ));
        }
        Self::verify_repositories(repositories_before)
    }

    pub fn preview_profile(&self, profile: &str) -> Outcome<Preview> {
        if profile == PROFILE_ALL {
            return self.preview_all();
        }
        let resources = self.profile_resources(profile)?;
        let state = self.state_manifest()?;
        let mut reset_resources = Vec::new();
        for (resource, path) in resources {
            let mut item = Dict::new();
            item.insert("name", resource);
            item.insert("path", path.as_str());
            item.insert("present", lexists(&path));
            item.insert("manifest_sha256", resource_digest(&path)?);
            reset_resources.push(item);
        }
        Ok(Preview {
            action: "reset_profile",
            state_root: self.state_root.clone(),
            state_manifest_sha256: json_digest(&manifest_value(&state)),
            state_files: state.len(),
            registered_repositories: self.registered_repository_snapshots()?,
            active_run_ids: self.active_run_ids()?,
            profile: Some(profile.to_string()),
            reset_resources,
            machine_state_not_reset: UNRESETTABLE_MACHINE_STATE.to_vec(),
            ..Preview::default()
        })
    }

    pub fn reset_profile(
        &self,
        profile: &str,
        execute: bool,
        confirm_daemon_stopped: bool,
        confirm_profile: Option<&str>,
    ) -> Outcome<Completed> {
        if !execute || !confirm_daemon_stopped || confirm_profile != Some(profile) {
            return Err(refuse(
                format!(
                    "Profile reset requires --execute, --confirm-daemon-stopped, and \
                     --confirm-profile {profile}."
                ),
                "Stop Relay writers, review the profile preview, then repeat its exact profile name.",
            ));
        }
        if profile == PROFILE_ALL {
            return self.reset_all();
        }
        let preview = self.preview_profile(profile)?;
        if !preview.active_run_ids.is_empty() {
            return Err(refuse(
                format!(
                    "Profile reset refused active or review-blocking runs: {}",
                    preview
                        .active_run_ids
                        .iter()
                        .map(i64::to_string)
                        .collect::<Vec<_>>()
                        .join(", ")
                ),
                "Drain, finish, cancel, or reconcile every listed run before reset.",
            ));
        }
        let active_processes = self.active_relay_processes()?;
        if !active_processes.is_empty() {
            return Err(refuse(
                format!(
                    "Profile reset refused active Relay processes: {}",
                    active_processes.join(", ")
                ),
                "Quit Relay Runner and its bridge, daemon, and TTS workers before retrying.",
            ));
        }
        let repositories_before = preview.registered_repositories.clone();
        fs::create_dir_all(&self.trash_root).map_err(io_at(Path::new(&self.trash_root)))?;
        let destination = join(
            &self.trash_root,
            &format!(
                "relay-runner-{profile}-{}-{}",
                timestamp(),
                &random_hex()[..8]
            ),
        );
        {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new()
                .mode(0o700)
                .create(&destination)
                .map_err(io_at(Path::new(&destination)))?;
        }
        let manifest_path = join(&destination, "reset-recovery.json");
        let mut manifest = Dict::new();
        manifest.insert("schema_version", 3_i64);
        manifest.insert("action", "reset_profile");
        manifest.insert("profile", profile);
        manifest.insert("moved_at", timestamp());
        manifest.insert("resources", Value::List(Vec::new()));
        manifest.insert(
            "registered_repositories",
            Value::List(
                repositories_before
                    .iter()
                    .cloned()
                    .map(Value::Dict)
                    .collect(),
            ),
        );
        manifest.insert("restore_requires_daemon_stopped", true);
        manifest.insert("repositories_must_not_be_mutated", true);
        manifest.insert(
            "machine_state_not_reset",
            Value::List(
                UNRESETTABLE_MACHINE_STATE
                    .iter()
                    .map(|item| Value::from(*item))
                    .collect(),
            ),
        );
        if let Err(error) = write_json_atomic(&manifest_path, &Value::Dict(manifest.clone())) {
            fs::remove_dir(&destination)?;
            return Err(refuse(
                format!(
                    "Could not persist reset recovery journal: {}",
                    os_error_text(&error, None)
                ),
                "Nothing was moved; repair available storage and retry the deliberate reset.",
            ));
        }
        let mut moved: Vec<(String, String)> = Vec::new();
        let attempt = (|| -> Outcome<()> {
            self.inject("before_profile_move")?;
            let mut resources: Vec<Value> = Vec::new();
            for (index, (resource, source)) in
                self.profile_resources(profile)?.into_iter().enumerate()
            {
                if !lexists(&source) {
                    continue;
                }
                let target = join(&destination, &format!("{index:02}-{resource}"));
                let mut record = Dict::new();
                record.insert("name", resource.as_str());
                record.insert("original_path", source.as_str());
                record.insert("trashed_path", target.as_str());
                resources.push(Value::Dict(record));
                manifest.insert("resources", Value::List(resources.clone()));
                write_json_atomic(&manifest_path, &Value::Dict(manifest.clone()))
                    .map_err(io_at(Path::new(&manifest_path)))?;
                fs::rename(&source, &target).map_err(io_at(Path::new(&source)))?;
                moved.push((source, target));
                self.inject(&format!("after_profile_move:{resource}"))?;
            }
            Ok(())
        })();
        if let Err(failure) = attempt {
            restore_moved_resources(&moved)?;
            if is_file(&manifest_path) && !is_symlink(&manifest_path) {
                fs::remove_file(&manifest_path)?;
            }
            if exists(&destination) && is_empty_dir(&destination)? {
                fs::remove_dir(&destination)?;
            }
            return Err(failure);
        }
        self.inject("after_profile_move")?;
        Self::verify_repositories(&repositories_before)?;
        Ok(Completed {
            recovery_manifest: Some(manifest_path),
            trashed_state: Some(destination),
            profile: Some(profile.to_string()),
            ..Completed::new("reset_profile")
        })
    }

    fn run(&self, argv: &[&str]) -> Result<String, String> {
        let argv: Vec<String> = argv.iter().map(|part| part.to_string()).collect();
        match &self.command_runner {
            Some(runner) => runner(&argv),
            None => run_command(&argv),
        }
    }

    /// RR-618: whether the defaults domain holds any value.
    fn defaults_present(&self) -> bool {
        self.run(&["/usr/bin/defaults", "export", &self.defaults_domain, "-"])
            .is_ok_and(|plist| plist.contains("<key>"))
    }

    /// RR-618: the launchd jobs `all` stops before it removes anything.
    fn launchd_jobs(&self) -> [(&'static str, Vec<String>); 2] {
        // SAFETY: getuid cannot fail.
        let uid = unsafe { libc::getuid() };
        [
            (
                "launchd-orchestrator",
                vec![
                    "/bin/launchctl".to_string(),
                    "bootout".to_string(),
                    format!("gui/{uid}/{ORCHESTRATOR_LAUNCHD_LABEL}"),
                ],
            ),
            (
                "launchd-voice-bridge",
                vec![
                    "/bin/launchctl".to_string(),
                    "remove".to_string(),
                    VOICE_BRIDGE_LAUNCHD_LABEL.to_string(),
                ],
            ),
        ]
    }

    /// RR-618: the `all` profile's read-only inventory. Each item names its
    /// disposition: `trash` (recoverable from reset-recovery.json), `delete`,
    /// `edit` (only Relay's lines of a shared file), or `command`.
    pub fn preview_all(&self) -> Outcome<Preview> {
        let state = self.state_manifest()?;
        let mut reset_resources = Vec::new();
        let item = |name: &str, path: &str, disposition: &str, present: Value| {
            let mut item = Dict::new();
            item.insert("name", name);
            item.insert("path", path);
            item.insert("disposition", disposition);
            item.insert("present", present);
            item
        };
        for (name, command) in self.launchd_jobs() {
            reset_resources.push(item(name, &command.join(" "), "command", Value::Null));
        }
        reset_resources.push(item(
            "defaults-domain",
            &self.defaults_domain,
            "trash",
            Value::Bool(self.defaults_present()),
        ));
        let moved = self.profile_resources(PROFILE_ALL)?;
        for (name, path) in &moved {
            let disposition = if is_special(path) { "delete" } else { "trash" };
            let mut entry = item(name, path, disposition, Value::Bool(lexists(path)));
            let digest = if is_special(path) {
                None
            } else {
                resource_digest(path)?
            };
            entry.insert("manifest_sha256", digest);
            reset_resources.push(entry);
        }
        for (name, path) in all_profile_removals(&self.home_root, &self.temporary_root, &moved) {
            reset_resources.push(item(&name, &path, "delete", Value::Bool(lexists(&path))));
        }
        for file in SharedFile::ALL {
            let path = file.path(&self.home_root);
            let present = fs::read_to_string(&path)
                .ok()
                .and_then(|text| file.edited(&text, &self.state_root))
                .is_some();
            reset_resources.push(item(file.name(), &path, "edit", Value::Bool(present)));
        }
        reset_resources.push(item(
            "tcc-permissions",
            &self.bundle_identifier,
            "command",
            Value::Null,
        ));
        Ok(Preview {
            action: "reset_profile",
            state_root: self.state_root.clone(),
            state_manifest_sha256: json_digest(&manifest_value(&state)),
            state_files: state.len(),
            registered_repositories: self.registered_repository_snapshots()?,
            active_run_ids: self.active_run_ids()?,
            profile: Some(PROFILE_ALL.to_string()),
            reset_resources,
            machine_state_not_reset: ALL_PROFILE_NOT_RESET.to_vec(),
            ..Preview::default()
        })
    }

    /// RR-618: stops Relay's launchd jobs, then waits for its processes to end.
    fn stop_relay_jobs(&self) -> Outcome<()> {
        for (_, command) in self.launchd_jobs() {
            let argv: Vec<&str> = command.iter().map(String::as_str).collect();
            // Not loaded is the usual answer, and fine.
            let _ = self.run(&argv);
        }
        let deadline = std::time::Instant::now() + self.process_wait;
        loop {
            let active = self.active_relay_processes()?;
            if active.is_empty() {
                return Ok(());
            }
            if std::time::Instant::now() >= deadline {
                return Err(refuse(
                    format!(
                        "Reset refused active Relay processes: {}",
                        active.join(", ")
                    ),
                    "Quit Relay Runner and its bridge, daemon, and workers, then retry the reset.",
                ));
            }
            std::thread::sleep(std::time::Duration::from_millis(250));
        }
    }

    /// RR-618: the full reset. Unlike the narrow profiles it does not wait
    /// for runs to drain: the run ledger and worker worktrees are part of
    /// what it removes, and registered repositories are never touched.
    fn reset_all(&self) -> Outcome<Completed> {
        self.stop_relay_jobs()?;
        let repositories_before = self.registered_repository_snapshots()?;
        fs::create_dir_all(&self.trash_root).map_err(io_at(Path::new(&self.trash_root)))?;
        let destination = join(
            &self.trash_root,
            &format!(
                "relay-runner-{PROFILE_ALL}-{}-{}",
                timestamp(),
                &random_hex()[..8]
            ),
        );
        {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new()
                .mode(0o700)
                .create(&destination)
                .map_err(io_at(Path::new(&destination)))?;
        }
        let manifest_path = join(&destination, "reset-recovery.json");
        let mut manifest = Dict::new();
        manifest.insert("schema_version", 3_i64);
        manifest.insert("action", "reset_profile");
        manifest.insert("profile", PROFILE_ALL);
        manifest.insert("moved_at", timestamp());
        manifest.insert("resources", Value::List(Vec::new()));
        manifest.insert(
            "registered_repositories",
            Value::List(
                repositories_before
                    .iter()
                    .cloned()
                    .map(Value::Dict)
                    .collect(),
            ),
        );
        manifest.insert("restore_requires_daemon_stopped", true);
        manifest.insert("repositories_must_not_be_mutated", true);
        manifest.insert(
            "machine_state_not_reset",
            Value::List(
                ALL_PROFILE_NOT_RESET
                    .iter()
                    .map(|item| Value::from(*item))
                    .collect(),
            ),
        );
        let save = |manifest: &Dict| {
            write_json_atomic(&manifest_path, &Value::Dict(manifest.clone()))
                .map_err(io_at(Path::new(&manifest_path)))
        };
        save(&manifest)?;
        let mut failures: Vec<String> = Vec::new();
        let mut deleted: Vec<Value> = Vec::new();
        let mut edited: Vec<Value> = Vec::new();

        // Through cfprefsd, so a cached copy is not written back later.
        if self.defaults_present() {
            let backup = join(&destination, "defaults.plist");
            let exported = self.run(&[
                "/usr/bin/defaults",
                "export",
                &self.defaults_domain,
                &backup,
            ]);
            match exported
                .and_then(|_| self.run(&["/usr/bin/defaults", "delete", &self.defaults_domain]))
            {
                Ok(_) => manifest.insert("defaults_backup", backup.as_str()),
                Err(error) => failures.push(format!("defaults {}: {error}", self.defaults_domain)),
            }
            save(&manifest)?;
        }

        let moved_resources = self.profile_resources(PROFILE_ALL)?;
        let mut resources: Vec<Value> = Vec::new();
        for (index, (resource, source)) in moved_resources.iter().enumerate() {
            if !lexists(source) {
                continue;
            }
            if is_special(source) {
                match remove_any(source) {
                    Ok(()) => deleted.push(Value::from(source.as_str())),
                    Err(error) => failures.push(os_error_text(&error, Some(Path::new(source)))),
                }
                continue;
            }
            let target = join(&destination, &format!("{index:02}-{resource}"));
            let mut record = Dict::new();
            record.insert("name", resource.as_str());
            record.insert("original_path", source.as_str());
            record.insert("trashed_path", target.as_str());
            resources.push(Value::Dict(record));
            manifest.insert("resources", Value::List(resources.clone()));
            save(&manifest)?;
            if let Err(error) = fs::rename(source, &target) {
                resources.pop();
                manifest.insert("resources", Value::List(resources.clone()));
                save(&manifest)?;
                failures.push(os_error_text(&error, Some(Path::new(source))));
            }
        }

        for (_, path) in
            all_profile_removals(&self.home_root, &self.temporary_root, &moved_resources)
        {
            if !lexists(&path) {
                continue;
            }
            match remove_any(&path) {
                Ok(()) => deleted.push(Value::from(path.as_str())),
                Err(error) => failures.push(os_error_text(&error, Some(Path::new(&path)))),
            }
        }
        // The download folder Relay created, once nothing else is in it.
        let kokoro = join(&self.home_root, ".local/share/kokoro");
        if is_dir(&kokoro) && !is_symlink(&kokoro) && is_empty_dir(&kokoro)? {
            fs::remove_dir(&kokoro).map_err(io_at(Path::new(&kokoro)))?;
            deleted.push(Value::from(kokoro.as_str()));
        }
        manifest.insert("deleted", Value::List(deleted));
        save(&manifest)?;

        for file in SharedFile::ALL {
            let path = file.path(&self.home_root);
            if is_symlink(&path) {
                continue;
            }
            let Some(text) = fs::read_to_string(&path).ok() else {
                continue;
            };
            let Some(updated) = file.edited(&text, &self.state_root) else {
                continue;
            };
            let original = join(&destination, &format!("{}.original", file.name()));
            let result =
                fs::copy(&path, &original).and_then(|_| write_preserving_mode(&path, &updated));
            match result {
                Ok(()) => {
                    let mut record = Dict::new();
                    record.insert("name", file.name());
                    record.insert("path", path.as_str());
                    record.insert("original_copy", original.as_str());
                    edited.push(Value::Dict(record));
                }
                Err(error) => failures.push(os_error_text(&error, Some(Path::new(&path)))),
            }
        }
        manifest.insert("edited", Value::List(edited));
        save(&manifest)?;

        if let Err(error) = self.run(&["/usr/bin/tccutil", "reset", "All", &self.bundle_identifier])
        {
            failures.push(format!(
                "tccutil reset All {}: {error}",
                self.bundle_identifier
            ));
        }
        manifest.insert(
            "failures",
            Value::List(
                failures
                    .iter()
                    .map(|failure| Value::from(failure.as_str()))
                    .collect(),
            ),
        );
        save(&manifest)?;
        Self::verify_repositories(&repositories_before)?;
        if !failures.is_empty() {
            return Err(refuse(
                format!("Reset left some items in place: {}", failures.join("; ")),
                "Quit anything still using them, then run the all reset again.",
            ));
        }
        Ok(Completed {
            recovery_manifest: Some(manifest_path),
            trashed_state: Some(destination),
            profile: Some(PROFILE_ALL.to_string()),
            ..Completed::new("reset_profile")
        })
    }

    /// `reset_state`: the compatibility reset for the Relay-owned profile,
    /// which only the ported tests still call.
    #[cfg(test)]
    pub fn reset_state(
        &self,
        execute: bool,
        confirm_daemon_stopped: bool,
        confirm_profile: Option<&str>,
    ) -> Outcome<Completed> {
        self.reset_profile(
            PROFILE_RELAY_OWNED,
            execute,
            confirm_daemon_stopped,
            confirm_profile,
        )
    }

    pub fn capture_evidence(
        &self,
        output: &str,
        installer_context: &str,
        startup_outcome: &str,
        source_app: Option<&str>,
        incident_bundle: Option<&str>,
    ) -> Outcome<Completed> {
        let app_evidence = match source_app {
            None => Value::Null,
            Some(source_app) => {
                let app = resolve_user(source_app)?;
                Self::validate_app_bundle(&app)?;
                let info = read_plist(&join(&app, "Contents/Info.plist"))?;
                let field = |key: &str| info.get(key).cloned().unwrap_or(Value::Null);
                let mut evidence = Dict::new();
                evidence.insert("bundle_name", name(&app));
                evidence.insert("bundle_identifier", field("CFBundleIdentifier"));
                evidence.insert("short_version", field("CFBundleShortVersionString"));
                evidence.insert("build_version", field("CFBundleVersion"));
                evidence.insert(
                    "bundle_manifest_sha256",
                    json_digest(&manifest_value(&tree_manifest(Path::new(&app))?)),
                );
                Value::Dict(evidence)
            }
        };
        let incident_evidence = match incident_bundle {
            None => Value::Null,
            Some(incident_bundle) => {
                let bundle = resolve_user(incident_bundle)?;
                if !is_file(&bundle) {
                    return Err(refuse(
                        "Incident/support bundle must be a file.",
                        "Create the bundle first, then record only its filename and checksum.",
                    ));
                }
                let content = fs::read(&bundle).map_err(io_at(Path::new(&bundle)))?;
                let mut evidence = Dict::new();
                evidence.insert("filename", name(&bundle));
                evidence.insert("bytes", content.len() as i64);
                evidence.insert("sha256", hex_digest(&content));
                Value::Dict(evidence)
            }
        };
        let destination = resolve_user(output)?;
        let mut document = Dict::new();
        document.insert("schema_version", 1_i64);
        document.insert("captured_at", timestamp());
        document.insert("installer_context", installer_context);
        // Python recorded its interpreter (`sys.version`); the runtime is
        // now relay-rs, so its version string stands in.
        document.insert("runtime_version", crate::VERSION);
        document.insert("startup_outcome", startup_outcome);
        document.insert("app", app_evidence);
        document.insert("incident_support_bundle", incident_evidence);
        document.insert("source_content_captured", false);
        write_json_atomic(&destination, &Value::Dict(document))
            .map_err(io_at(Path::new(&destination)))?;
        Ok(Completed {
            evidence_path: Some(destination),
            ..Completed::new("capture_evidence")
        })
    }
}

/// `_restore_moved_resources`: put back what a failed reset moved, newest
/// first, without overwriting anything that reappeared.
fn restore_moved_resources(moved: &[(String, String)]) -> Outcome<()> {
    for (original, trashed) in moved.iter().rev() {
        if lexists(trashed) && !lexists(original) {
            fs::create_dir_all(parent(original))?;
            fs::rename(trashed, original)?;
        }
    }
    Ok(())
}

/// `shutil.copytree(source, destination, symlinks=True)`: symlinks copied as
/// links, file contents with their permissions and times.
fn copy_tree(source: &Path, destination: &Path) -> Outcome<()> {
    fs::create_dir(destination).map_err(io_at(destination))?;
    let mut children: Vec<PathBuf> = fs::read_dir(source)
        .map_err(io_at(source))?
        .filter_map(|entry| entry.ok().map(|entry| entry.path()))
        .collect();
    children.sort();
    for child in children {
        let target = destination.join(child.file_name().unwrap_or_default());
        let metadata = fs::symlink_metadata(&child).map_err(io_at(&child))?;
        if metadata.file_type().is_symlink() {
            std::os::unix::fs::symlink(fs::read_link(&child)?, &target).map_err(io_at(&target))?;
        } else if metadata.is_dir() {
            copy_tree(&child, &target)?;
        } else {
            fs::copy(&child, &target).map_err(io_at(&child))?;
            let times = fs::FileTimes::new()
                .set_accessed(metadata.accessed()?)
                .set_modified(metadata.modified()?);
            // Best effort, as for a read-only file the times cannot be set
            // through a writable handle.
            if let Ok(file) = File::options().write(true).open(&target) {
                let _ = file.set_times(times);
            }
        }
    }
    let metadata = fs::metadata(source)?;
    fs::set_permissions(
        destination,
        fs::Permissions::from_mode(metadata.mode() & 0o7777),
    )?;
    Ok(())
}

/// `plistlib.loads(path.read_bytes())`, through `plutil`, which reads XML
/// and binary property lists alike.
fn read_plist(path: &str) -> Outcome<Dict> {
    let output = Command::new("/usr/bin/plutil")
        .args(["-convert", "json", "-o", "-", "--", path])
        .stdin(Stdio::null())
        .output()
        .map_err(io_at(Path::new("/usr/bin/plutil")))?;
    match json::parse_bytes(&output.stdout) {
        Some(Value::Dict(info)) if output.status.success() => Ok(info),
        _ => Err(Failure::Other(format!(
            "InvalidFileException: {path} is not a readable property list"
        ))),
    }
}

/// `_read_recovery_manifest`.
fn read_recovery_manifest(recovery_manifest: &str) -> Outcome<(String, Dict)> {
    let expanded = paths::expanduser(recovery_manifest)
        .map_err(|error| Failure::Other(format!("RuntimeError: {}", error.message)))?;
    let candidate = if expanded.starts_with('/') {
        expanded
    } else {
        let cwd = std::env::current_dir()?;
        join(&cwd.to_string_lossy(), &expanded)
    };
    if is_symlink(&candidate) {
        return Err(refuse(
            "Reset recovery manifest must not be a symlink.",
            "Use the original reset-recovery.json inside the Relay Trash backup directory.",
        ));
    }
    let invalid = |detail: String| {
        refuse(
            format!("Reset recovery manifest is invalid: {detail}"),
            "Select the reset-recovery.json inside the moved Trash directory.",
        )
    };
    let bytes = fs::read(&candidate)
        .map_err(|error| invalid(os_error_text(&error, Some(Path::new(&candidate)))))?;
    let text = String::from_utf8(bytes).map_err(|_| {
        Failure::Other("UnicodeDecodeError: the recovery manifest is not UTF-8".to_string())
    })?;
    let Some(document) = json::parse(&text) else {
        return Err(invalid("not valid JSON".to_string()));
    };
    let Value::Dict(document) = document else {
        return Err(refuse(
            "Reset recovery manifest is not an object.",
            "Select the original reset-recovery.json.",
        ));
    };
    Ok((candidate, document))
}

/// `_validate_profile_recovery_resources`: the manifest must sit in its own
/// Relay Trash backup and name only the profile's allowlisted resources.
fn validate_profile_recovery_resources(
    manifest_path: &str,
    profile: &str,
    resources: &[Value],
    expected_resources: &[(String, String)],
    trash_root: &str,
) -> Outcome<()> {
    let backup_root = parent(manifest_path);
    if name(manifest_path) != "reset-recovery.json"
        || paths::normalize(&parent(&backup_root)) != paths::normalize(trash_root)
        || !name(&backup_root).starts_with(&format!("relay-runner-{profile}-"))
        || is_symlink(&backup_root)
    {
        return Err(refuse(
            "Profile recovery manifest is not in the expected Relay Trash backup location.",
            "Use the original reset-recovery.json inside its Relay profile backup directory.",
        ));
    }
    let expected: HashMap<&str, (String, String)> = expected_resources
        .iter()
        .enumerate()
        .map(|(index, (resource, path))| {
            (
                resource.as_str(),
                (
                    paths::resolve(path),
                    join(&backup_root, &format!("{index:02}-{resource}")),
                ),
            )
        })
        .collect();
    let tampered = || {
        refuse(
            "Profile recovery manifest has a resource outside the declared profile allowlist.",
            "Restore the original untampered recovery manifest.",
        )
    };
    let mut seen: Vec<String> = Vec::new();
    for item in resources {
        let Value::Dict(item) = item else {
            return Err(refuse(
                "Profile recovery manifest has an invalid resource inventory.",
                "Restore the original untampered recovery manifest.",
            ));
        };
        let Some(Value::Str(resource)) = item.get("name") else {
            return Err(tampered());
        };
        if seen.contains(resource) {
            return Err(tampered());
        }
        let Some((expected_target, expected_backup)) = expected.get(resource.as_str()) else {
            return Err(tampered());
        };
        seen.push(resource.clone());
        let matches = matches!(
            (item.get("trashed_path"), item.get("original_path")),
            (Some(Value::Str(backup)), Some(Value::Str(original)))
                if backup == expected_backup && original == expected_target
        );
        if !matches {
            return Err(refuse(
                "Profile recovery manifest resource paths do not match the declared profile allowlist.",
                "Restore the original untampered recovery manifest.",
            ));
        }
    }
    Ok(())
}

fn str_field(item: &Dict, key: &str) -> String {
    item.get(key).map(Value::py_str).unwrap_or_default()
}

/// `FreshInstallCoordinator.restore_profile`.
pub fn restore_profile(recovery_manifest: &str, options: &RestoreOptions) -> Outcome<Completed> {
    if !options.execute || !options.confirm_daemon_stopped {
        return Err(refuse(
            "Profile restore requires --execute and --confirm-daemon-stopped.",
            "Stop Relay writers and rerun the recorded restore.",
        ));
    }
    let (path, document) = read_recovery_manifest(recovery_manifest)?;
    let profile = document
        .get("profile")
        .filter(|value| value.truthy())
        .map(Value::py_str)
        .unwrap_or_default();
    if !document
        .get("action")
        .is_some_and(|action| action.is_str("reset_profile"))
        || !RESET_PROFILES.contains(&profile.as_str())
        || options.confirm_profile.as_deref() != Some(profile.as_str())
    {
        return Err(refuse(
            "Profile recovery manifest or confirmation does not match a supported profile.",
            "Use the exact reset-recovery.json and repeat its profile name.",
        ));
    }
    let resources = match document.get("resources") {
        Some(Value::List(resources)) if !resources.is_empty() => resources.clone(),
        _ => {
            return Err(refuse(
                "Profile recovery manifest has no recoverable resource inventory.",
                "Restore the original untampered recovery manifest.",
            ));
        }
    };
    let expected_home = match &options.home_root {
        Some(home_root) => resolve_user(home_root)?,
        None => paths::resolve(&home()?),
    };
    let expected_state = match &options.state_root {
        Some(state_root) => resolve_user(state_root)?,
        None => join(&expected_home, "Library/Application Support/relay-runner"),
    };
    let expected_temporary = resolve_user(&options.temporary_root)?;
    let expected_trash = match &options.trash_root {
        Some(trash_root) => resolve_user(trash_root)?,
        None => join(&expected_home, ".Trash"),
    };
    let expected_resources = profile_resources(
        &profile,
        &expected_state,
        &expected_home,
        &expected_temporary,
    )?;
    validate_profile_recovery_resources(
        &path,
        &profile,
        &resources,
        &expected_resources,
        &expected_trash,
    )?;
    let moves: Vec<(String, String)> = resources
        .iter()
        .filter_map(Value::as_dict)
        .map(|item| {
            (
                str_field(item, "trashed_path"),
                str_field(item, "original_path"),
            )
        })
        .collect();
    for (source, target) in &moves {
        if !lexists(source) || lexists(target) {
            return Err(refuse(
                "Automatic profile restore would overwrite state or use an ambiguous backup.",
                "Move new state aside only after review, then use the original recovery manifest.",
            ));
        }
    }
    let Some(Value::List(snapshots)) = document.get("registered_repositories") else {
        return Err(refuse(
            "Recovery manifest has no repository safety evidence.",
            "Restore the original untampered recovery manifest.",
        ));
    };
    verify_repository_snapshots(snapshots)?;
    for (source, target) in &moves {
        fs::create_dir_all(parent(target))?;
        fs::rename(source, target)?;
    }
    verify_repository_snapshots(snapshots)?;
    Ok(Completed {
        recovery_manifest: Some(path),
        profile: Some(profile),
        ..Completed::new("restore_profile")
    })
}

/// `FreshInstallCoordinator.restore_reset`: a profile restore, or the
/// schema-1 restore of a whole moved state root.
pub fn restore_reset(recovery_manifest: &str, options: &RestoreOptions) -> Outcome<Completed> {
    if !options.execute || !options.confirm_daemon_stopped {
        return Err(refuse(
            "State restore requires --execute and explicit confirmation that Relay writers are stopped.",
            "Stop the app/daemon and rerun the recorded restore.",
        ));
    }
    let (path, document) = read_recovery_manifest(recovery_manifest)?;
    if document
        .get("action")
        .is_some_and(|action| action.is_str("reset_profile"))
    {
        return restore_profile(&path, options);
    }
    let field = |key: &str| {
        document
            .get(key)
            .filter(|value| value.truthy())
            .map(Value::py_str)
            .unwrap_or_default()
    };
    let moved = paths::resolve(&field("trashed_state"));
    let target = paths::resolve(&field("original_state_root"));
    let expected_path = join(
        &parent(&moved),
        &format!("{}.reset-recovery.json", name(&moved)),
    );
    if paths::normalize(&path) != expected_path || !is_dir(&moved) || is_symlink(&moved) {
        return Err(refuse(
            "Moved state directory no longer matches its recovery manifest.",
            "Locate the exact recorded Trash directory; do not merge ambiguous state.",
        ));
    }
    if exists(&target) {
        if is_dir(&target) && !is_symlink(&target) && is_empty_dir(&target)? {
            fs::remove_dir(&target)?;
        } else {
            return Err(refuse(
                "Relay created new non-empty state after reset; automatic restore would overwrite it.",
                "Stop writers and explicitly reconcile or move the new state first.",
            ));
        }
    }
    let Some(Value::List(repositories)) = document.get("registered_repositories") else {
        return Err(refuse(
            "Recovery manifest has no repository safety evidence.",
            "Restore the original untampered recovery manifest.",
        ));
    };
    verify_repository_snapshots(repositories)?;
    fs::create_dir_all(parent(&target))?;
    fs::rename(&moved, &target)?;
    verify_repository_snapshots(repositories)?;
    Ok(Completed {
        recovery_manifest: Some(path),
        ..Completed::new("restore_state")
    })
}

// -- the command line -------------------------------------------------------------------

const SPEC: Spec = Spec {
    prog: "relay-runner-fresh-install",
    usage: "relay-runner-fresh-install [-h] [--reset-state | --reset-profile {relay-owned,voice-models,provider-integrations,all} | --restore-reset RESTORE_RESET | --restore-profile RESTORE_PROFILE | --capture-evidence CAPTURE_EVIDENCE] [--app APP] [--destination DESTINATION] [--state-root STATE_ROOT] [--trash-root TRASH_ROOT] [--home-root HOME_ROOT] [--temporary-root TEMPORARY_ROOT] [--execute] [--confirm-daemon-stopped] [--confirm-profile {relay-owned,voice-models,provider-integrations,all}] [--installer-context INSTALLER_CONTEXT] [--startup-outcome STARTUP_OUTCOME] [--incident-bundle INCIDENT_BUNDLE]",
    help: "\nPreserving reinstall and recoverable Relay state reset\n\n\
           options:\n  \
           -h, --help            show this help message and exit\n  \
           --reset-state         Deprecated alias for --reset-profile relay-owned\n  \
           --reset-profile {relay-owned,voice-models,provider-integrations,all}\n  \
           --restore-reset RESTORE_RESET\n  \
           --restore-profile RESTORE_PROFILE\n  \
           --capture-evidence CAPTURE_EVIDENCE\n  \
           --app APP             Reviewed Relay Runner.app source for normal reinstall\n  \
           --destination DESTINATION\n  \
           --state-root STATE_ROOT\n  \
           --trash-root TRASH_ROOT\n  \
           --home-root HOME_ROOT\n  \
           --temporary-root TEMPORARY_ROOT\n  \
           --execute\n  \
           --confirm-daemon-stopped\n  \
           --confirm-profile {relay-owned,voice-models,provider-integrations,all}\n  \
           --installer-context INSTALLER_CONTEXT\n  \
           --startup-outcome STARTUP_OUTCOME\n  \
           --incident-bundle INCIDENT_BUNDLE",
    options: &[
        Opt::flag("--reset-state"),
        Opt::choice("--reset-profile", &RESET_PROFILES),
        Opt::value("--restore-reset"),
        Opt::value("--restore-profile"),
        Opt::value("--capture-evidence"),
        Opt::value("--app"),
        Opt::value("--destination"),
        Opt::value("--state-root"),
        Opt::value("--trash-root"),
        Opt::value("--home-root"),
        Opt::value("--temporary-root"),
        Opt::flag("--execute"),
        Opt::flag("--confirm-daemon-stopped"),
        Opt::choice("--confirm-profile", &RESET_PROFILES),
        Opt::value("--installer-context"),
        Opt::value("--startup-outcome"),
        Opt::value("--incident-bundle"),
    ],
    positionals: &[],
    exclusive: &[
        "--reset-state",
        "--reset-profile",
        "--restore-reset",
        "--restore-profile",
        "--capture-evidence",
    ],
};

/// `fresh_install_cli.main()` after parsing: the operation the flags select.
fn execute(parsed: &crate::cli::Parsed) -> Outcome<Value> {
    let home = home()?;
    let state_root = parsed.value("--state-root").map_or_else(
        || join(&home, "Library/Application Support/relay-runner"),
        str::to_string,
    );
    let home_root = parsed.value("--home-root").unwrap_or(&home).to_string();
    let temporary_root = parsed
        .value("--temporary-root")
        .unwrap_or("/tmp")
        .to_string();
    let trash_root = parsed.value("--trash-root").map(str::to_string);
    let execute = parsed.flag("--execute");
    let confirm_daemon_stopped = parsed.flag("--confirm-daemon-stopped");
    let confirm_profile = parsed.value("--confirm-profile");
    let restore = || RestoreOptions {
        execute,
        confirm_daemon_stopped,
        confirm_profile: confirm_profile.map(str::to_string),
        state_root: Some(state_root.clone()),
        home_root: Some(home_root.clone()),
        temporary_root: temporary_root.clone(),
        trash_root: trash_root.clone(),
    };
    if let Some(manifest) = parsed.value("--restore-profile") {
        return Ok(restore_profile(manifest, &restore())?.as_value());
    }
    if let Some(manifest) = parsed.value("--restore-reset") {
        return Ok(restore_reset(manifest, &restore())?.as_value());
    }
    let coordinator = Coordinator::new(Roots {
        state_root: state_root.clone(),
        trash_root: trash_root.clone(),
        home_root: Some(home_root.clone()),
        temporary_root: temporary_root.clone(),
    })?;
    let profile = parsed
        .value("--reset-profile")
        .or_else(|| parsed.flag("--reset-state").then_some(PROFILE_RELAY_OWNED));
    if let Some(output) = parsed.value("--capture-evidence") {
        return Ok(coordinator
            .capture_evidence(
                output,
                parsed
                    .value("--installer-context")
                    .unwrap_or("manual install"),
                parsed.value("--startup-outcome").unwrap_or("not recorded"),
                parsed.value("--app"),
                parsed.value("--incident-bundle"),
            )?
            .as_value());
    }
    if let Some(profile) = profile {
        return Ok(if execute {
            coordinator
                .reset_profile(profile, true, confirm_daemon_stopped, confirm_profile)?
                .as_value()
        } else {
            coordinator.preview_profile(profile)?.as_value()
        });
    }
    let Some(app) = parsed.value("--app") else {
        return Err(refuse(
            "Normal reinstall requires --app <reviewed Relay Runner.app>.",
            "Build/select the app bundle, run preflight, then add --execute.",
        ));
    };
    let default_destination = default_destination();
    let destination = parsed
        .value("--destination")
        .unwrap_or(&default_destination);
    Ok(if execute {
        coordinator.reinstall(app, destination, true)?.as_value()
    } else {
        coordinator.preview_reinstall(app, destination)?.as_value()
    })
}

/// RR-574: `/Applications` when this account can write to it, otherwise the
/// standard account's `~/Applications`, as the app's own installer chooses.
fn default_destination() -> String {
    let writable = std::ffi::CString::new("/Applications")
        // SAFETY: a valid NUL-terminated path; access only reads it.
        .is_ok_and(|path| unsafe { libc::access(path.as_ptr(), libc::W_OK) } == 0);
    if writable {
        "/Applications/Relay Runner.app".to_string()
    } else {
        paths::expanduser("~/Applications/Relay Runner.app")
            .unwrap_or_else(|_| "/Applications/Relay Runner.app".to_string())
    }
}

pub fn run(arguments: &[String]) -> u8 {
    let parsed = match SPEC.parse(arguments) {
        Ok(parsed) => parsed,
        Err(exit) => return exit.report(),
    };
    let mut answer = Dict::new();
    match execute(&parsed) {
        Ok(result) => {
            answer.insert("ok", true);
            answer.insert("result", result);
            println!(
                "{}",
                relay_artifacts::rollout::dumps_indent_sorted(&Value::Dict(answer))
            );
            0
        }
        Err(Failure::Refused {
            message, recovery, ..
        }) => {
            answer.insert("ok", false);
            answer.insert("error", message);
            answer.insert("recovery", recovery);
            println!(
                "{}",
                relay_artifacts::history::dumps_indent(&Value::Dict(answer))
            );
            2
        }
        Err(Failure::Other(message)) => {
            eprintln!("relay-runner-fresh-install: {message}");
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// HEAD, refs, status and the `.orchestrator/` tree of the fixture repository.
    type RepoSnapshot = (Vec<u8>, Vec<u8>, Vec<u8>, BTreeMap<String, Vec<u8>>);

    /// `FreshInstallTests`' fixture: a registered repository with dirty and
    /// untracked files, Relay state that registers it, and two app bundles.
    struct Fixture {
        root: String,
        state: String,
        trash: String,
        home: String,
        tmp: String,
        repo: String,
        source_app: String,
        destination_app: String,
    }

    impl Fixture {
        fn new() -> Self {
            let base =
                std::env::temp_dir().join(format!("relay-fresh-install-tests-{}", random_hex()));
            fs::create_dir_all(&base).unwrap();
            let root = paths::resolve(&base.to_string_lossy());
            let fixture = Self {
                state: join(&root, "Application Support/relay-runner"),
                trash: join(&root, "Trash"),
                home: join(&root, "home"),
                tmp: join(&root, "tmp"),
                repo: join(&root, "registered-project"),
                source_app: join(&root, "build/Relay Runner.app"),
                destination_app: join(&root, "Applications/Relay Runner.app"),
                root,
            };
            fixture.make_repo();
            fixture.make_state();
            make_app(&fixture.source_app, b"new-app");
            make_app(&fixture.destination_app, b"old-app");
            fixture
        }

        /// The coordinator with no running processes and, since the fixture
        /// bundles are marker bytes rather than signed Mach-O bundles, no
        /// signing check.
        fn coordinator(&self) -> Coordinator {
            let mut coordinator = Coordinator::new(Roots {
                state_root: self.state.clone(),
                trash_root: Some(self.trash.clone()),
                home_root: Some(self.home.clone()),
                temporary_root: self.tmp.clone(),
            })
            .unwrap();
            coordinator.active_process_detector = Some(Box::new(Vec::new));
            coordinator.identity_check = Some(Box::new(|_, _| Ok(())));
            coordinator
        }

        fn restore_options(&self) -> RestoreOptions {
            RestoreOptions {
                execute: true,
                confirm_daemon_stopped: true,
                confirm_profile: Some(PROFILE_RELAY_OWNED.to_string()),
                state_root: Some(self.state.clone()),
                home_root: Some(self.home.clone()),
                temporary_root: self.tmp.clone(),
                trash_root: Some(self.trash.clone()),
            }
        }

        fn git(&self, arguments: &[&str]) -> Vec<u8> {
            let output = Command::new("git")
                .arg("-C")
                .arg(&self.repo)
                .args(arguments)
                .output()
                .unwrap();
            assert!(output.status.success(), "git {arguments:?} failed");
            output.stdout
        }

        fn make_repo(&self) {
            fs::create_dir_all(&self.repo).unwrap();
            self.git(&["init", "--initial-branch=main", "--quiet"]);
            fs::write(join(&self.repo, "source.txt"), "source\n").unwrap();
            fs::create_dir_all(join(&self.repo, ".orchestrator")).unwrap();
            fs::write(
                join(&self.repo, ".orchestrator/config.toml"),
                "prefix = \"FX\"\nnext_id = 1\n",
            )
            .unwrap();
            self.git(&["add", "."]);
            self.git(&[
                "-c",
                "user.name=Fresh Install Tests",
                "-c",
                "user.email=fresh@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "-m",
                "fixture",
            ]);
            fs::write(join(&self.repo, "source.txt"), "dirty source\n").unwrap();
            fs::write(join(&self.repo, "untracked.txt"), "untracked\n").unwrap();
        }

        fn make_state(&self) {
            let registry = join(&self.state, "projects/registry-v2.json");
            fs::create_dir_all(parent(&registry)).unwrap();
            let mut project = Dict::new();
            project.insert("project_id", "fixture-project");
            project.insert("last_resolved_path", paths::resolve(&self.repo));
            project.insert("availability", "available");
            let mut document = Dict::new();
            document.insert("schema_version", 2_i64);
            document.insert("active_project_id", "fixture-project");
            document.insert("projects", Value::List(vec![Value::Dict(project)]));
            fs::write(&registry, json::dumps(&Value::Dict(document))).unwrap();
            fs::write(join(&self.state, "config.toml"), "provider = 'codex'\n").unwrap();
            fs::create_dir_all(join(&self.state, "artifacts/fixture-project")).unwrap();
            fs::write(
                join(
                    &self.state,
                    "artifacts/fixture-project/materialization.json",
                ),
                "{}\n",
            )
            .unwrap();
        }

        fn repo_snapshot(&self) -> RepoSnapshot {
            (
                self.git(&["rev-parse", "HEAD"]),
                self.git(&["for-each-ref", "--format=%(refname) %(objectname)"]),
                self.git(&["status", "--porcelain=v1", "-z", "--untracked-files=all"]),
                tree(&join(&self.repo, ".orchestrator")),
            )
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn make_app(path: &str, marker: &[u8]) {
        fs::create_dir_all(join(path, "Contents/MacOS")).unwrap();
        fs::write(
            join(path, "Contents/Info.plist"),
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
             <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
             <plist version=\"1.0\">\n<dict>\n\
             \t<key>CFBundleIdentifier</key>\n\t<string>com.relayrunner.app</string>\n\
             \t<key>CFBundleShortVersionString</key>\n\t<string>0.0-test</string>\n\
             \t<key>CFBundleVersion</key>\n\t<string>1</string>\n\
             </dict>\n</plist>\n",
        )
        .unwrap();
        fs::write(join(path, "Contents/MacOS/relay-runner"), marker).unwrap();
    }

    /// Every regular file below `root` and its bytes.
    fn tree(root: &str) -> BTreeMap<String, Vec<u8>> {
        fn walk(root: &Path, directory: &Path, files: &mut BTreeMap<String, Vec<u8>>) {
            let Ok(entries) = fs::read_dir(directory) else {
                return;
            };
            for entry in entries.flatten() {
                let path = entry.path();
                let metadata = fs::symlink_metadata(&path).unwrap();
                if metadata.is_dir() {
                    walk(root, &path, files);
                } else if metadata.is_file() {
                    let relative = path
                        .strip_prefix(root)
                        .unwrap()
                        .to_string_lossy()
                        .into_owned();
                    files.insert(relative, fs::read(&path).unwrap());
                }
            }
        }
        let mut files = BTreeMap::new();
        walk(Path::new(root), Path::new(root), &mut files);
        files
    }

    fn is_refused(outcome: &Outcome<Completed>) -> bool {
        matches!(outcome, Err(Failure::Refused { .. }))
    }

    #[test]
    fn normal_reinstall_requires_execute_and_preserves_all_state_and_registered_repositories() {
        let fixture = Fixture::new();
        let state_before = tree(&fixture.state);
        let repo_before = fixture.repo_snapshot();
        let preview = fixture
            .coordinator()
            .preview_reinstall(&fixture.source_app, &fixture.destination_app)
            .unwrap();
        assert!(preview.state_files > 0);
        assert_eq!(preview.registered_repositories.len(), 1);
        assert!(is_refused(&fixture.coordinator().reinstall(
            &fixture.source_app,
            &fixture.destination_app,
            false
        )));

        let result = fixture
            .coordinator()
            .reinstall(&fixture.source_app, &fixture.destination_app, true)
            .unwrap();

        assert!(result.state_preserved);
        assert!(result.repositories_preserved);
        assert_eq!(tree(&fixture.state), state_before);
        assert_eq!(fixture.repo_snapshot(), repo_before);
        assert_eq!(
            fs::read(join(
                &fixture.destination_app,
                "Contents/MacOS/relay-runner"
            ))
            .unwrap(),
            b"new-app"
        );
        let backup = result
            .replaced_app_backup
            .expect("the replaced app is kept");
        assert_eq!(
            fs::read(join(&backup, "Contents/MacOS/relay-runner")).unwrap(),
            b"old-app"
        );
    }

    #[test]
    fn deliberate_reset_moves_only_owned_state_to_trash_and_restore_is_exact() {
        let fixture = Fixture::new();
        let state_before = tree(&fixture.state);
        let repo_before = fixture.repo_snapshot();
        assert!(is_refused(
            &fixture.coordinator().reset_state(true, false, None)
        ));

        let result = fixture
            .coordinator()
            .reset_state(true, true, Some(PROFILE_RELAY_OWNED))
            .unwrap();

        assert!(!exists(&fixture.state));
        let trashed = result.trashed_state.clone().unwrap();
        let manifest = result.recovery_manifest.clone().unwrap();
        assert!(is_dir(&trashed));
        assert!(is_file(&manifest));
        let moved_state = join(&trashed, "00-application-support");
        assert_eq!(tree(&moved_state), state_before);
        assert_eq!(fixture.repo_snapshot(), repo_before);
        let Some(Value::Dict(recovery)) = json::parse(&fs::read_to_string(&manifest).unwrap())
        else {
            panic!("the recovery manifest is a JSON object");
        };
        assert!(
            recovery
                .get("repositories_must_not_be_mutated")
                .is_some_and(|value| matches!(value, Value::Bool(true)))
        );

        let restored = restore_reset(&manifest, &fixture.restore_options()).unwrap();

        assert!(restored.state_preserved);
        assert_eq!(tree(&fixture.state), state_before);
        assert_eq!(fixture.repo_snapshot(), repo_before);
        assert!(!exists(&moved_state));
    }

    #[test]
    fn reset_refuses_active_runs_and_processes_and_recovers_an_interrupted_move() {
        let fixture = Fixture::new();
        let mut busy = fixture.coordinator();
        busy.active_process_detector = Some(Box::new(|| vec!["123 /relay-runner".to_string()]));
        let refused =
            busy.reset_profile(PROFILE_RELAY_OWNED, true, true, Some(PROFILE_RELAY_OWNED));
        assert!(
            matches!(&refused, Err(Failure::Refused { message, .. }) if message.contains("active Relay processes")),
            "{refused:?}"
        );

        let preference = join(
            &fixture.home,
            "Library/Preferences/com.relayrunner.app.plist",
        );
        fs::create_dir_all(parent(&preference)).unwrap();
        fs::write(&preference, "preferences\n").unwrap();
        let mut interrupted = fixture.coordinator();
        interrupted.failure_injector = Some(Box::new(|stage| {
            if stage == "after_profile_move:preferences" {
                Err("simulated interruption".to_string())
            } else {
                Ok(())
            }
        }));
        let failed =
            interrupted.reset_profile(PROFILE_RELAY_OWNED, true, true, Some(PROFILE_RELAY_OWNED));
        assert!(matches!(
            failed,
            Err(Failure::Refused { injected: true, .. })
        ));
        assert!(is_dir(&fixture.state));
        assert_eq!(fs::read_to_string(&preference).unwrap(), "preferences\n");

        let runs = join(&fixture.state, "orchestrator/runs.db");
        fs::create_dir_all(parent(&runs)).unwrap();
        let connection = rusqlite::Connection::open(&runs).unwrap();
        connection
            .execute_batch(
                "CREATE TABLE runs (id INTEGER PRIMARY KEY, state TEXT);\
                 INSERT INTO runs VALUES (41, 'Reviewing'), (42, 'Done');",
            )
            .unwrap();
        drop(connection);
        let refused = fixture.coordinator().reset_profile(
            PROFILE_RELAY_OWNED,
            true,
            true,
            Some(PROFILE_RELAY_OWNED),
        );
        assert!(
            matches!(&refused, Err(Failure::Refused { message, .. }) if message.ends_with("runs: 41")),
            "{refused:?}"
        );
    }

    #[test]
    fn voice_profile_preview_lists_only_its_models() {
        let fixture = Fixture::new();
        let preview = fixture
            .coordinator()
            .preview_profile(PROFILE_VOICE_MODELS)
            .unwrap();
        let names: Vec<String> = preview
            .reset_resources
            .iter()
            .map(|item| item.get("name").unwrap().py_str())
            .collect();
        assert_eq!(names, ["kokoro-model", "kokoro-voices"]);
        assert!(
            preview
                .machine_state_not_reset
                .contains(&"Keychain credentials")
        );
        let Value::Dict(value) = preview.as_value() else {
            panic!("a preview is an object");
        };
        assert!(
            value
                .get("source_app")
                .is_some_and(|value| matches!(value, Value::Null))
        );
    }

    #[test]
    fn state_roots_must_be_relay_owned_by_name() {
        let refused = Coordinator::new(Roots {
            state_root: "/tmp/not-relay".to_string(),
            trash_root: None,
            home_root: None,
            temporary_root: "/tmp".to_string(),
        });
        assert!(
            matches!(refused, Err(Failure::Refused { message, .. }) if message.starts_with("State root is not Relay-owned"))
        );
        let refused = Coordinator::new(Roots {
            state_root: "/relay-runner".to_string(),
            trash_root: None,
            home_root: None,
            temporary_root: "/tmp".to_string(),
        });
        assert!(
            matches!(refused, Err(Failure::Refused { message, .. }) if message.starts_with("Refusing unsafe"))
        );
    }

    #[test]
    fn process_detection_skips_only_its_own_installer_lineage() {
        let listing = "\
            100 1 /Applications/Relay Runner.app/Contents/MacOS/relay-runner\n\
            200 300 /x/relay-rs fresh-install --reset-profile relay-owned\n\
            300 1 /bin/bash /x/scripts/relay-runner-fresh-install --reset-profile relay-owned\n\
            400 1 python /workspace/relay-runner/services/fresh_install_cli.py --reset-profile relay-owned\n\
            500 1 /Applications/Relay Runner.app/Contents/MacOS/relay-orchestrator --port 0\n\
            600 1 /Applications/Relay Runner.app/Contents/MacOS/relay-orchestrator-mcp\n\
            700 1 /usr/bin/vim notes.txt\n\
            800 1 /x/relay-rs bridge --config c --relay\n";
        assert_eq!(
            relay_processes_in(listing, 200).unwrap(),
            [
                "100 1 /Applications/Relay Runner.app/Contents/MacOS/relay-runner",
                "400 1 python /workspace/relay-runner/services/fresh_install_cli.py --reset-profile relay-owned",
                "500 1 /Applications/Relay Runner.app/Contents/MacOS/relay-orchestrator --port 0",
                "800 1 /x/relay-rs bridge --config c --relay",
            ]
        );
        assert!(relay_processes_in("abc 1 x\n", 1).is_err());
        assert!(relay_processes_in("12\n", 1).is_err());
    }

    #[test]
    fn cli_requires_an_app_for_a_reinstall_and_rejects_two_actions() {
        let arguments = |values: &[&str]| -> Vec<String> {
            values.iter().map(|value| value.to_string()).collect()
        };
        assert!(
            SPEC.parse(&arguments(&[
                "--reset-state",
                "--reset-profile",
                "voice-models"
            ]))
            .is_err()
        );
        let parsed = SPEC
            .parse(&arguments(&["--state-root", "/tmp/x/relay-runner"]))
            .unwrap();
        assert!(matches!(
            execute(&parsed),
            Err(Failure::Refused { message, .. }) if message.starts_with("Normal reinstall requires --app")
        ));
    }

    /// RR-618: a temporary home seeded with every item the `all` profile
    /// owns, the sign-ins and unrelated files it must keep, and a test
    /// defaults domain standing in for `com.relayrunner.app`.
    struct AllFixture {
        fixture: Fixture,
        domain: String,
        commands: std::rc::Rc<std::cell::RefCell<Vec<Vec<String>>>>,
    }

    const CLAUDE_JSON: &str = r#"{
  "numStartups": 12,
  "mcpServers": {
    "github": {"type": "stdio", "command": "github-mcp"},
    "relay-app": {"type": "stdio", "command": "/Applications/Relay Runner.app/Contents/MacOS/relay-app-mcp"},
    "relay-orchestrator": {"type": "stdio", "command": "relay-orchestrator-mcp"}
  },
  "projects": {
    "STATE/general-tasks": {"hasTrustDialogAccepted": true},
    "/Users/someone/dev/app": {"hasTrustDialogAccepted": true, "allowedTools": []}
  },
  "oauthAccount": {"emailAddress": "person@example.invalid"}
}
"#;

    const CODEX_TOML: &str = "model = \"gpt-5\"\n\n\
        [mcp_servers.github]\ncommand = \"github-mcp\"\n\n\
        [mcp_servers.relay-actions]\ncommand = \"relay-actions-mcp\"\n\n\
        [mcp_servers.relay-actions.env]\nA = \"1\"\n\n\
        [mcp_servers.\"relay-vision\"]\ncommand = \"relay-vision-mcp\"\n\n\
        [projects.\"/Users/someone/dev/app\"]\ntrust_level = \"trusted\"\n";

    const AUTHORIZED_KEYS: &str = "ssh-ed25519 AAAAC3NzaUser person@laptop\n\
        command=\"'/x/relay-remote-shell' --device d1\",restrict ssh-ed25519 AAAAdevice relay-remote:d1\n\
        command=\"'/x/relay-remote-shell' --pair p1\",restrict ssh-ed25519 AAAApair relay-remote-pair:p1\n";

    impl AllFixture {
        fn new() -> Self {
            let fixture = Fixture::new();
            let home = fixture.home.clone();
            let write = |relative: &str, content: &str| {
                let path = join(&home, relative);
                fs::create_dir_all(parent(&path)).unwrap();
                fs::write(path, content).unwrap();
            };
            // What made the reinstall resume at Finish setup: onboarding flags.
            for flag in [".onboarded", ".onboarding-started", ".agent-choice-v1"] {
                fs::write(join(&fixture.state, flag), "").unwrap();
            }
            for relative in [
                "Library/Preferences/com.relayrunner.app.plist",
                "Library/Caches/com.relayrunner.app/Cache.db",
                "Library/LaunchAgents/com.relay.orchestrator.plist",
                ".local/share/kokoro/kokoro-v1.0.onnx",
                ".local/share/kokoro/voices-v1.0.bin",
                ".local/share/kokoro/kokoro-v1.0.onnx.download",
                ".local/share/kokoro/voices-v1.0.bin.download",
                "Library/Application Support/FluidAudio/Models/parakeet/model.bin",
                "Library/HTTPStorages/com.relayrunner.app/httpstorages.sqlite",
                "Library/HTTPStorages/com.relayrunner.app.binarycookies",
                "Library/Saved Application State/com.relayrunner.app.savedState/data.data",
                "Library/WebKit/com.relayrunner.app/WebsiteData/x",
                ".claude/commands/relay-bridge.md",
                ".claude/commands/relay-stop.md",
                ".claude/commands/relay-dispatch.md",
                ".claude/commands/relay-workflow.md",
                ".claude/commands/relay-link-project.md",
                ".claude/commands/relay-orchestrate.md",
            ] {
                write(relative, "relay");
            }
            for provider in [".claude", ".codex"] {
                for skill in [
                    "relay-bridge",
                    "relay-stop",
                    "relay-dispatch",
                    "relay-workflow",
                ] {
                    write(
                        &format!("{provider}/skills/{skill}/SKILL.md"),
                        "relay skill",
                    );
                }
            }
            write(
                ".claude.json",
                &CLAUDE_JSON.replace("STATE", &fixture.state),
            );
            write(".codex/config.toml", CODEX_TOML);
            write(".ssh/authorized_keys", AUTHORIZED_KEYS);
            // Sign-ins and unrelated files the reset keeps.
            for relative in [
                ".codex/auth.json",
                ".claude/.credentials.json",
                ".claude/settings.json",
                ".claude/skills/my-skill/SKILL.md",
                ".claude/commands/my-command.md",
                ".local/bin/claude",
                "Library/Application Support/OtherApp/data",
                "Library/Preferences/com.example.other.plist",
            ] {
                write(relative, "keep");
            }
            // Relay's temporary files, a FIFO among them, and other people's.
            fs::create_dir_all(&fixture.tmp).unwrap();
            for name in [
                "voice_bridge.spool",
                "voice_cmd_claimed.json",
                "tts_debug.log",
                &paths::per_user_name("relay_orchestrator.port"),
                "relay_board_now.txt",
            ] {
                fs::write(join(&fixture.tmp, name), "relay").unwrap();
            }
            fs::create_dir_all(join(&fixture.tmp, "relay-sessions/abc")).unwrap();
            fs::write(join(&fixture.tmp, "relay-sessions/abc/spool"), "relay").unwrap();
            let fifo = std::ffi::CString::new(join(&fixture.tmp, "voice_in.fifo")).unwrap();
            // SAFETY: a valid NUL-terminated path.
            assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
            fs::write(join(&fixture.tmp, "relayed-notes.txt"), "keep").unwrap();
            fs::write(join(&fixture.tmp, "other.txt"), "keep").unwrap();

            let domain = format!("com.relayrunner.reset-test.{}", random_hex());
            let status = Command::new("/usr/bin/defaults")
                .args([
                    "write",
                    &domain,
                    "com.relayrunner.onboarding.resume.step",
                    "agentLogin",
                ])
                .status()
                .unwrap();
            assert!(status.success());
            Self {
                fixture,
                domain,
                commands: Default::default(),
            }
        }

        /// The coordinator, with launchctl and tccutil recorded instead of
        /// run, and defaults run only against the test domain.
        fn coordinator(&self) -> Coordinator {
            let mut coordinator = self.fixture.coordinator();
            coordinator.defaults_domain = self.domain.clone();
            coordinator.bundle_identifier = "com.relayrunner.reset-test".to_string();
            let commands = self.commands.clone();
            let domain = self.domain.clone();
            coordinator.command_runner = Some(Box::new(move |argv: &[String]| {
                commands.borrow_mut().push(argv.to_vec());
                if argv[0] == "/usr/bin/defaults" {
                    assert_eq!(argv[2], domain, "defaults must only touch the test domain");
                    return run_command(argv);
                }
                Ok(String::new())
            }));
            coordinator
        }

        fn defaults_present(&self) -> bool {
            Command::new("/usr/bin/defaults")
                .args(["export", &self.domain, "-"])
                .output()
                .is_ok_and(|output| String::from_utf8_lossy(&output.stdout).contains("<key>"))
        }
    }

    impl Drop for AllFixture {
        fn drop(&mut self) {
            let _ = Command::new("/usr/bin/defaults")
                .args(["delete", &self.domain])
                .output();
        }
    }

    #[test]
    fn all_profile_preview_lists_everything_and_execute_removes_it_but_keeps_sign_ins() {
        let all = AllFixture::new();
        let home = all.fixture.home.clone();
        let tmp = all.fixture.tmp.clone();
        let repo_before = all.fixture.repo_snapshot();
        assert!(all.defaults_present());

        let preview = all.coordinator().preview_profile(PROFILE_ALL).unwrap();
        let listed: HashMap<String, (String, String, bool)> = preview
            .reset_resources
            .iter()
            .map(|item| {
                (
                    item.string("name"),
                    (
                        item.string("path"),
                        item.string("disposition"),
                        matches!(item.get("present"), Some(Value::Bool(true))),
                    ),
                )
            })
            .collect();
        let present = |name: &str| {
            let (_, _, present) = listed
                .get(name)
                .unwrap_or_else(|| panic!("{name} not listed"));
            assert!(present, "{name} not present in the preview");
        };
        for name in [
            "application-support",
            "preferences",
            "cache",
            "orchestrator-launch-agent",
            "kokoro-model",
            "kokoro-voices",
            "kokoro-model-download",
            "kokoro-voices-download",
            "fluidaudio-models",
            "http-storage",
            "http-cookies",
            "saved-application-state",
            "webkit-data",
            "codex-relay-bridge-skill",
            "codex-relay-workflow-skill",
            "claude-relay-dispatch-skill",
            "claude-relay-stop-command",
            "claude-relay-link-project-command",
            "claude-relay-orchestrate-command",
            "claude-relay-mcp-servers",
            "codex-relay-mcp-servers",
            "relay-remote-authorized-keys",
            "defaults-domain",
            "temporary-voice_bridge.spool",
            "temporary-tts_debug.log",
            "temporary-relay-sessions",
            "temporary-voice_cmd_claimed.json",
            "temporary-relay_board_now.txt",
            "temporary-voice_in.fifo",
        ] {
            present(name);
        }
        present(&format!(
            "temporary-{}",
            paths::per_user_name("relay_orchestrator.port")
        ));
        for name in [
            "launchd-orchestrator",
            "launchd-voice-bridge",
            "tcc-permissions",
        ] {
            assert_eq!(listed[name].1, "command");
        }
        assert_eq!(listed["temporary-voice_in.fifo"].1, "delete");
        assert_eq!(listed["application-support"].1, "trash");
        assert!(!listed.contains_key("temporary-other.txt"));
        assert!(!listed.contains_key("temporary-relayed-notes.txt"));
        // The preview is read-only.
        assert!(exists(&join(&all.fixture.state, ".onboarded")));
        assert!(all.defaults_present());
        assert!(all.commands.borrow().iter().all(|argv| argv[1] == "export"));

        let coordinator = all.coordinator();
        assert!(is_refused(&coordinator.reset_profile(
            PROFILE_ALL,
            true,
            true,
            None
        )));
        let completed = coordinator
            .reset_profile(PROFILE_ALL, true, true, Some(PROFILE_ALL))
            .unwrap();

        for (name, (path, disposition, _)) in &listed {
            if disposition != "command" && disposition != "edit" && name != "defaults-domain" {
                assert!(!lexists(path), "{name} survived the reset at {path}");
            }
        }
        assert!(!exists(&join(&home, ".local/share/kokoro")));
        assert!(!all.defaults_present());
        let commands = all.commands.borrow();
        assert!(commands.iter().any(|argv| argv[0] == "/bin/launchctl"
            && argv[1] == "bootout"
            && argv[2].ends_with("/com.relay.orchestrator")));
        assert!(
            commands
                .iter()
                .any(|argv| argv[..] == ["/bin/launchctl", "remove", "com.relay.voicebridge"])
        );
        assert!(commands.iter().any(|argv| argv[..]
            == [
                "/usr/bin/tccutil",
                "reset",
                "All",
                "com.relayrunner.reset-test"
            ]));
        drop(commands);

        let claude = fs::read_to_string(join(&home, ".claude.json")).unwrap();
        let Some(Value::Dict(claude)) = json::parse(&claude) else {
            panic!("claude.json is not JSON")
        };
        let servers = claude.get("mcpServers").and_then(Value::as_dict).unwrap();
        assert_eq!(
            servers.iter().map(|(key, _)| key).collect::<Vec<_>>(),
            ["github"]
        );
        let projects = claude.get("projects").and_then(Value::as_dict).unwrap();
        assert_eq!(
            projects.iter().map(|(key, _)| key).collect::<Vec<_>>(),
            ["/Users/someone/dev/app"]
        );
        assert!(claude.get("oauthAccount").is_some());
        assert!(matches!(claude.get("numStartups"), Some(Value::Int(12))));
        assert_eq!(
            fs::read_to_string(join(&home, ".codex/config.toml")).unwrap(),
            "model = \"gpt-5\"\n\n[mcp_servers.github]\ncommand = \"github-mcp\"\n\n\
             [projects.\"/Users/someone/dev/app\"]\ntrust_level = \"trusted\"\n"
        );
        assert_eq!(
            fs::read_to_string(join(&home, ".ssh/authorized_keys")).unwrap(),
            "ssh-ed25519 AAAAC3NzaUser person@laptop\n"
        );
        for relative in [
            ".codex/auth.json",
            ".claude/.credentials.json",
            ".claude/settings.json",
            ".claude/skills/my-skill/SKILL.md",
            ".claude/commands/my-command.md",
            ".local/bin/claude",
            "Library/Application Support/OtherApp/data",
            "Library/Preferences/com.example.other.plist",
        ] {
            assert_eq!(
                fs::read_to_string(join(&home, relative)).unwrap(),
                "keep",
                "{relative}"
            );
        }
        for name in ["other.txt", "relayed-notes.txt"] {
            assert_eq!(fs::read_to_string(join(&tmp, name)).unwrap(), "keep");
        }
        assert_eq!(all.fixture.repo_snapshot(), repo_before);

        // What it moved to Trash comes back with the recorded restore, and
        // the edited files' originals and the defaults are kept beside it.
        let trashed = completed.trashed_state.unwrap();
        assert!(is_file(&join(
            &trashed,
            "claude-relay-mcp-servers.original"
        )));
        assert!(is_file(&join(&trashed, "defaults.plist")));
        let options = RestoreOptions {
            confirm_profile: Some(PROFILE_ALL.to_string()),
            ..all.fixture.restore_options()
        };
        restore_profile(&completed.recovery_manifest.unwrap(), &options).unwrap();
        assert!(exists(&join(&all.fixture.state, ".onboarded")));
        assert!(exists(&join(&home, ".codex/skills/relay-bridge/SKILL.md")));
    }

    #[test]
    fn all_profile_refuses_while_relay_processes_keep_running() {
        let all = AllFixture::new();
        let mut coordinator = all.coordinator();
        coordinator.active_process_detector = Some(Box::new(|| {
            vec!["42 1 /Applications/Relay Runner.app/Contents/MacOS/relay-runner".to_string()]
        }));
        coordinator.process_wait = std::time::Duration::ZERO;
        assert!(is_refused(&coordinator.reset_profile(
            PROFILE_ALL,
            true,
            true,
            Some(PROFILE_ALL)
        )));
        assert!(exists(&join(&all.fixture.state, ".onboarded")));
        assert!(all.defaults_present());
        assert!(
            fs::read_dir(&all.fixture.trash).map_or(true, |mut entries| entries.next().is_none())
        );
    }

    #[test]
    fn shared_file_edits_remove_only_relay_lines() {
        assert_eq!(without_relay_codex_servers("model = \"x\"\n"), None);
        assert_eq!(
            without_relay_codex_servers(
                "[mcp_servers.relay-app]\ncommand = \"a\"\n[mcp_servers . relay-app . env]\nB = 1\n[tui]\nx = 1\n"
            )
            .as_deref(),
            Some("[tui]\nx = 1\n")
        );
        assert_eq!(
            without_relay_codex_servers("[mcp_servers.relay-apps]\ncommand = \"a\"\n"),
            None
        );
        assert_eq!(
            without_relay_remote_keys("ssh-ed25519 AAAA me@host\n"),
            None
        );
        assert_eq!(
            without_relay_remote_keys(
                "a relay-remote:x\nb relay-remote-pair:y\nc mine relay-remote\n"
            )
            .as_deref(),
            Some("c mine relay-remote\n")
        );
        assert_eq!(
            without_relay_claude_entries("not json", "/s/relay-runner"),
            None
        );
        assert_eq!(
            without_relay_claude_entries(r#"{"mcpServers": {"github": {}}}"#, "/s/relay-runner"),
            None
        );
        assert_eq!(
            without_relay_claude_entries(
                r#"{"projects": {"/s/relay-runner-other": {}, "/s/relay-runner/w": {}}}"#,
                "/s/relay-runner"
            )
            .as_deref(),
            Some("{\n  \"projects\": {\n    \"/s/relay-runner-other\": {}\n  }\n}\n")
        );
    }
}
