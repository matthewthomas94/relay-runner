//! Relay Remote wire protocol (docs/specs/relay-remote.md, "Wire protocol").
//!
//! Rust twin of `Sources/RelayRemoteProtocol`. Both agree byte for byte on
//! `tests/RelayRemoteProtocolTests/Vectors`. Pure data code: no sockets.
//!
//! Every frame is checked against one field table on the way in and on the
//! way out, as the Python twin's `_validate` is, so an invalid frame never
//! reaches the wire and an invalid line never becomes a frame.

use std::collections::{HashSet, VecDeque};

use crate::json::{self, Dict, Value};

pub const PROTOCOL_VERSION: i64 = 1;
pub const MAX_LINE_BYTES: usize = 64 * 1024;
pub const DEFAULT_DEDUP_WINDOW: usize = 1024;
pub const REPLAY_MAX_FRAMES: usize = 200;
pub const REPLAY_MAX_AGE: f64 = 300.0;
/// RR-457: base64 bytes of Mac-voiced audio per `speech_audio` frame.
pub const MAX_AUDIO_DATA_BYTES: usize = 32 * 1024;
/// RR-588: the largest `byte_size` a `media` frame names (a video's limit).
pub const MAX_MEDIA_BYTES: i64 = 100 * 1024 * 1024;
/// RR-588: base64 bytes of one `media_chunk`, as `speech_audio`'s.
pub const MAX_MEDIA_CHUNK_DATA_BYTES: usize = 32 * 1024;

const CONTROL_ACTIONS: &[&str] = &["stop", "interrupt", "cancel", "play", "replay"];
const SPEECH_CONTROL_ACTIONS: &[&str] = &["stop", "skip"];
const SPOKEN_BY: &[&str] = &["mac", "phone"];
const AUDIO_FORMATS: &[&str] = &["aac", "opus"];
/// RR-456: session control from the phone.
const SESSION_ACTIONS: &[&str] = &["list_projects", "start", "stop", "state"];
const SESSION_PHASES: &[&str] = &["none", "starting", "ready", "failed"];
/// RR-532: per-agent state, the Workspace feed and settings.
const AGENT_STATES: &[&str] = &[
    "off",
    "starting",
    "ready",
    "working",
    "listening",
    "playing",
];
const WORKSPACE_ACTIONS: &[&str] = &["list", "get"];
const TICKET_STATUSES: &[&str] = &["in_progress", "queued", "backlog"];
/// RR-551: a `workspace_ticket` also names `done`, a ticket that finished
/// while the phone had it open.
const TICKET_DETAIL_STATUSES: &[&str] = &["in_progress", "queued", "backlog", "done"];
const SETTINGS_ACTIONS: &[&str] = &["get", "set"];
/// RR-669: the notes library.
const NOTES_ACTIONS: &[&str] = &["list", "get", "text", "delete", "ask"];
const NOTE_TEXT_FORMATS: &[&str] = &["markdown", "transcript"];
const NOTE_TURN_ROLES: &[&str] = &["user", "assistant"];
const NOTE_RECORDING_STATES: &[&str] = &["recording", "paused", "completed"];
/// RR-672: where a recording from the phone is on the Mac.
const RECORDING_STATES: &[&str] = &[
    "receiving",
    "received",
    "transcribing",
    "saved",
    "refused",
    "failed",
];
/// RR-588: what a `media` frame carries.
const MEDIA_KINDS: &[&str] = &["image", "gif", "video", "snippet"];
/// `speech_coordinator.SPEECH_KINDS` and `SPEECH_SOURCES`.
const SPEECH_KINDS: &[&str] = &[
    "handoff",
    "progress",
    "clarification",
    "final",
    "fallback",
    "control",
];
const SPEECH_SOURCES: &[&str] = &[
    "messenger",
    "orchestrator",
    "lifecycle",
    "completion",
    "fallback",
];

/// `code` strings are identical to the Swift and Python `FrameError` codes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FrameError {
    pub code: &'static str,
    pub detail: String,
}

impl FrameError {
    fn new(code: &'static str, detail: impl Into<String>) -> Self {
        Self {
            code,
            detail: detail.into(),
        }
    }

    fn invalid(field: &str) -> Self {
        Self::new("invalid_field", field)
    }
}

// -- Frames -------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
pub struct Hello {
    pub device_id: String,
    pub device_name: String,
    pub app_version: String,
    pub resume_after_seq: Option<i64>,
    /// RR-454: the phone's Remote mode switch; absent means on.
    pub remote_mode: Option<bool>,
    /// RR-673: how long the note this phone is recording has run; absent
    /// means it records none.
    pub recording_seconds: Option<i64>,
    pub protocol: i64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Utterance {
    pub client_id: String,
    pub text: String,
    pub captured_at: String,
    /// RR-532: the agent slug the request is for; absent means the focused agent.
    pub agent: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Control {
    pub client_id: String,
    pub action: String,
    /// RR-532: the agent slug the control is for; absent means the focused agent.
    pub agent: Option<String>,
}

/// RR-454: on, the phone owns mic and speaker; off, speech plays on the Mac.
#[derive(Clone, Debug, PartialEq)]
pub struct RemoteMode {
    pub client_id: String,
    pub enabled: bool,
}

/// RR-673: the phone started recording a note, or saved or cancelled it. A
/// pause is still a recording.
#[derive(Clone, Debug, PartialEq)]
pub struct RecordingState {
    pub client_id: String,
    pub recording: bool,
    pub recording_seconds: Option<i64>,
}

/// RR-456: list projects, or start, stop or inspect the Mac's session.
#[derive(Clone, Debug, PartialEq)]
pub struct SessionCommand {
    pub client_id: String,
    pub action: String,
    pub project_id: Option<String>,
    /// RR-523: the agent slug to start; absent from older phone builds.
    pub agent: Option<String>,
}

/// One registered project inside `SessionState::projects` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct ProjectEntry {
    pub project_id: String,
    pub display_name: String,
    pub availability: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Ack {
    pub seq: i64,
    pub played: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Welcome {
    pub session_state: String,
    pub server_seq: i64,
    pub dropped: bool,
    pub resumed_from: Option<i64>,
    pub protocol: i64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Accepted {
    pub client_id: String,
    pub relay_command_seq: i64,
    pub relay_command_id: String,
    /// RR-532: the agent whose inbox took the utterance.
    pub agent: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Speech {
    pub seq: i64,
    pub kind: String,
    pub source: String,
    pub text: String,
    pub relay_command_seq: Option<i64>,
    /// RR-454: `mac` means Kokoro speaks it and the phone only shows the text.
    pub spoken_by: Option<String>,
    /// RR-457: true when `speech_audio` parts in the Mac's voice follow.
    pub audio: Option<bool>,
    /// RR-532: the agent speaking; absent means the focused agent.
    pub agent: Option<String>,
}

/// RR-457: one slice of the Mac's voice for the `speech` frame `seq`. It takes
/// no seq of its own and is replayed with the frame it voices.
#[derive(Clone, Debug, PartialEq)]
pub struct SpeechAudio {
    pub seq: i64,
    pub part: i64,
    pub parts: i64,
    pub format: String,
    pub sample_rate: i64,
    pub data: String,
    pub last: Option<bool>,
    /// RR-532: the agent of the `speech` frame this voices.
    pub agent: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SpeechControl {
    pub seq: i64,
    pub action: String,
    pub reason: Option<String>,
    /// RR-532: the agent whose speech stops; absent means every agent's.
    pub agent: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Status {
    pub seq: i64,
    pub text: String,
    /// RR-532: the agent the status is about, when it is about one.
    pub agent: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ErrorFrame {
    pub code: String,
    pub message: String,
}

/// RR-456: Relay Runner's session as the Mac app reports it.
#[derive(Clone, Debug, PartialEq)]
pub struct SessionState {
    pub app_running: bool,
    pub session: String,
    pub project_id: Option<String>,
    pub project_name: Option<String>,
    pub projects: Option<Vec<ProjectEntry>>,
    pub error: Option<String>,
    /// RR-523: the active agent's slug, and every running agent's in table order.
    pub active_agent: Option<String>,
    pub running_agents: Option<Vec<String>>,
    /// RR-532: one entry per agent in table order, running or not.
    pub agents: Option<Vec<AgentEntry>>,
    /// RR-669: true from a Mac that answers `notes_command`.
    pub notes: Option<bool>,
    /// RR-673: true while the Mac records a note, so nothing may be heard.
    pub recording: Option<bool>,
    /// RR-672: true from a Mac that takes `recording_offer`.
    pub recordings: Option<bool>,
}

/// RR-532: one agent inside `SessionState::agents` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct AgentEntry {
    pub agent: String,
    pub running: bool,
    /// One of `off`, `starting`, `ready`, `working`, `listening`, `playing`.
    pub state: String,
    pub working_on: Option<String>,
    /// One of `auto`, `direct`, `orchestrated`: the agent's work style.
    pub work_style: Option<String>,
}

/// RR-532: asks the Mac for its Workspace; answered with `workspace_state`.
/// RR-551: `get` names one ticket and is answered with `workspace_ticket`.
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceCommand {
    pub client_id: String,
    pub action: String,
    pub project_id: Option<String>,
    pub ticket_id: Option<String>,
}

/// RR-532: a project inside `WorkspaceState::projects` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceProject {
    pub id: String,
    pub name: String,
}

/// RR-532: a ticket inside `WorkspaceState::tickets` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceTicket {
    pub id: String,
    pub title: String,
    /// One of `in_progress`, `queued`, `backlog`.
    pub status: String,
    pub project_id: String,
    pub agent: Option<String>,
}

/// RR-532: the Mac's answer to `workspace_command`.
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceState {
    pub projects: Vec<WorkspaceProject>,
    pub tickets: Vec<WorkspaceTicket>,
    pub error: Option<String>,
    /// RR-535: the Mac held more open tickets than it sent.
    pub truncated: Option<bool>,
    /// RR-585: the Mac could not read the board just now and sent the last
    /// list it did read.
    pub stale: Option<bool>,
}

/// RR-551: the Mac's answer to `workspace_command` `get`: one ticket's text.
/// `markdown` is the ticket body (at most 64 KB of UTF-8) and `error` takes its
/// place when the ticket cannot be served.
#[derive(Clone, Debug, PartialEq)]
pub struct WorkspaceTicketDetail {
    pub project_id: String,
    pub ticket_id: String,
    pub title: Option<String>,
    /// One of `in_progress`, `queued`, `backlog`, `done`.
    pub status: Option<String>,
    pub agent: Option<String>,
    pub markdown: Option<String>,
    pub truncated: Option<bool>,
    pub error: Option<String>,
}

/// RR-532: `get`, or `set` with only the keys to change.
#[derive(Clone, Debug, PartialEq)]
pub struct SettingsCommand {
    pub client_id: String,
    pub action: String,
    /// Hundredths: 130 is 1.3x.
    pub speech_speed_percent: Option<i64>,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub sizing: Option<String>,
    /// With `work_style`: the agent whose work style changes.
    pub agent: Option<String>,
    pub work_style: Option<String>,
}

/// RR-532: one choice inside a `settings_state` option list (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct SettingOption {
    pub value: String,
    pub label: String,
}

/// RR-532: the Mac's settings, in answer to every `settings_command`.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct SettingsState {
    pub speech_speed_percent: Option<i64>,
    pub provider: Option<String>,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub sizing: Option<String>,
    pub model_options: Option<Vec<SettingOption>>,
    pub effort_options: Option<Vec<SettingOption>>,
    pub sizing_options: Option<Vec<SettingOption>>,
    pub error: Option<String>,
}

/// RR-588: an image, GIF or video an agent sends the phone. The app serves it
/// on the session-control channel, never the voice bridge; the bridge's codec
/// knows it so the twins agree on the vectors. `seq` is the app's own media
/// counter, not the bridge's.
#[derive(Clone, Debug, PartialEq)]
pub struct Media {
    pub seq: i64,
    pub media_id: String,
    pub agent: Option<String>,
    pub kind: String,
    pub mime: String,
    pub filename: String,
    pub byte_size: i64,
    pub sha256: String,
    pub caption: Option<String>,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub duration_ms: Option<i64>,
    /// RR-617: a snippet's language, for display only.
    pub language: Option<String>,
}

/// RR-588: one slice of a `media` item's bytes.
#[derive(Clone, Debug, PartialEq)]
pub struct MediaChunk {
    pub media_id: String,
    pub part: i64,
    pub parts: i64,
    pub data: String,
    pub last: Option<bool>,
}

/// RR-588: the phone's receipt or pull for a `media` item.
#[derive(Clone, Debug, PartialEq)]
pub struct MediaAck {
    pub media_id: String,
    pub received: bool,
    pub reason: Option<String>,
    pub next_part: Option<i64>,
}

/// RR-669: asks the Mac about its notes library. Every action but `list`
/// names a note, and its answer repeats `client_id`.
#[derive(Clone, Debug, PartialEq)]
pub struct NotesCommand {
    pub client_id: String,
    /// One of `list`, `get`, `text`, `delete`, `ask`.
    pub action: String,
    pub note_id: Option<String>,
    /// `text` only: `markdown` or `transcript`.
    pub format: Option<String>,
    /// `ask` only: the conversation, ending with the user's question.
    pub messages: Option<Vec<NoteTurn>>,
}

/// RR-669: one turn inside `NotesCommand::messages` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct NoteTurn {
    /// `user` or `assistant`.
    pub role: String,
    pub text: String,
}

/// RR-669: a note inside `NotesState::notes` (not a frame).
#[derive(Clone, Debug, PartialEq)]
pub struct NoteEntry {
    pub id: String,
    pub code: String,
    pub title: String,
    pub started_at: String,
    pub duration_seconds: Option<i64>,
    /// One of `recording`, `paused`, `completed`.
    pub recording_state: String,
    pub status: Option<String>,
}

/// RR-669: the answer to `notes_command` `list`, sent again when it changes.
#[derive(Clone, Debug, PartialEq)]
pub struct NotesState {
    pub notes: Vec<NoteEntry>,
    pub error: Option<String>,
    pub truncated: Option<bool>,
    pub stale: Option<bool>,
}

/// RR-669: the answer to `get`.
#[derive(Clone, Debug, PartialEq)]
pub struct NoteDetail {
    pub client_id: String,
    pub note_id: String,
    pub summary: Option<String>,
    pub has_markdown: Option<bool>,
    pub has_transcript: Option<bool>,
    pub error: Option<String>,
}

/// RR-669: one part of the answer to `text`, or only its `error`.
#[derive(Clone, Debug, PartialEq)]
pub struct NoteText {
    pub client_id: String,
    pub note_id: String,
    pub format: String,
    pub part: Option<i64>,
    pub parts: Option<i64>,
    /// Lowercase hex SHA-256 of the whole text.
    pub sha256: Option<String>,
    pub data: Option<String>,
    pub error: Option<String>,
}

/// RR-669: the answer to `delete`.
#[derive(Clone, Debug, PartialEq)]
pub struct NoteDeleted {
    pub client_id: String,
    pub note_id: String,
    pub deleted: bool,
    pub error: Option<String>,
}

/// RR-669: the answer to `ask`.
#[derive(Clone, Debug, PartialEq)]
pub struct NoteAnswer {
    pub client_id: String,
    pub note_id: String,
    pub text: Option<String>,
    pub truncated: Option<bool>,
    pub error: Option<String>,
}

/// RR-672: the phone offers a recording for the Mac to make a note of.
#[derive(Clone, Debug, PartialEq)]
pub struct RecordingOffer {
    pub recording_id: String,
    pub byte_size: i64,
    /// Lowercase hex SHA-256 of the whole file.
    pub sha256: String,
    pub started_at: String,
    /// From start to Save, pauses included.
    pub duration_ms: i64,
}

/// RR-672: one slice of a recording's file.
#[derive(Clone, Debug, PartialEq)]
pub struct RecordingChunk {
    pub recording_id: String,
    pub part: i64,
    pub parts: i64,
    pub data: String,
}

/// RR-672: where a recording is on the Mac.
#[derive(Clone, Debug, PartialEq)]
pub struct RecordingStatus {
    pub recording_id: String,
    /// One of `RECORDING_STATES`.
    pub state: String,
    pub next_part: Option<i64>,
    pub note_id: Option<String>,
    pub error: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Frame {
    Hello(Hello),
    Utterance(Utterance),
    Control(Control),
    RemoteMode(RemoteMode),
    RecordingState(RecordingState),
    SessionCommand(SessionCommand),
    Ack(Ack),
    Ping { t: i64 },
    Welcome(Welcome),
    Accepted(Accepted),
    Speech(Speech),
    SpeechAudio(SpeechAudio),
    SpeechControl(SpeechControl),
    Status(Status),
    Error(ErrorFrame),
    Pong { t: i64 },
    SessionState(SessionState),
    WorkspaceCommand(WorkspaceCommand),
    WorkspaceState(WorkspaceState),
    WorkspaceTicket(WorkspaceTicketDetail),
    SettingsCommand(SettingsCommand),
    SettingsState(SettingsState),
    Media(Media),
    MediaChunk(MediaChunk),
    MediaAck(MediaAck),
    NotesCommand(NotesCommand),
    NotesState(NotesState),
    NoteDetail(NoteDetail),
    NoteText(NoteText),
    NoteDeleted(NoteDeleted),
    NoteAnswer(NoteAnswer),
    RecordingOffer(RecordingOffer),
    RecordingChunk(RecordingChunk),
    RecordingStatus(RecordingStatus),
}

impl Frame {
    pub fn type_name(&self) -> &'static str {
        match self {
            Frame::Hello(_) => "hello",
            Frame::Utterance(_) => "utterance",
            Frame::Control(_) => "control",
            Frame::RemoteMode(_) => "remote_mode",
            Frame::RecordingState(_) => "recording_state",
            Frame::SessionCommand(_) => "session_command",
            Frame::Ack(_) => "ack",
            Frame::Ping { .. } => "ping",
            Frame::Welcome(_) => "welcome",
            Frame::Accepted(_) => "accepted",
            Frame::Speech(_) => "speech",
            Frame::SpeechAudio(_) => "speech_audio",
            Frame::SpeechControl(_) => "speech_control",
            Frame::Status(_) => "status",
            Frame::Error(_) => "error",
            Frame::Pong { .. } => "pong",
            Frame::SessionState(_) => "session_state",
            Frame::WorkspaceCommand(_) => "workspace_command",
            Frame::WorkspaceState(_) => "workspace_state",
            Frame::WorkspaceTicket(_) => "workspace_ticket",
            Frame::SettingsCommand(_) => "settings_command",
            Frame::SettingsState(_) => "settings_state",
            Frame::Media(_) => "media",
            Frame::MediaChunk(_) => "media_chunk",
            Frame::MediaAck(_) => "media_ack",
            Frame::NotesCommand(_) => "notes_command",
            Frame::NotesState(_) => "notes_state",
            Frame::NoteDetail(_) => "note_detail",
            Frame::NoteText(_) => "note_text",
            Frame::NoteDeleted(_) => "note_deleted",
            Frame::NoteAnswer(_) => "note_answer",
            Frame::RecordingOffer(_) => "recording_offer",
            Frame::RecordingChunk(_) => "recording_chunk",
            Frame::RecordingStatus(_) => "recording_status",
        }
    }

    /// The sequence number a replayable frame takes; `speech_audio` takes none.
    pub fn seq(&self) -> Option<i64> {
        match self {
            Frame::Speech(frame) => Some(frame.seq),
            Frame::SpeechControl(frame) => Some(frame.seq),
            Frame::Status(frame) => Some(frame.seq),
            _ => None,
        }
    }

    pub fn error(code: &str, message: &str) -> Frame {
        Frame::Error(ErrorFrame {
            code: code.to_string(),
            message: message.to_string(),
        })
    }

    /// The frame's fields as a JSON object, `None` fields left out.
    fn to_dict(&self) -> Dict {
        let mut out = Dict::new();
        fn opt<T: Clone + Into<Value>>(out: &mut Dict, key: &str, value: &Option<T>) {
            if let Some(value) = value {
                out.insert(key, value.clone());
            }
        }
        fn options(out: &mut Dict, key: &str, value: &Option<Vec<SettingOption>>) {
            if let Some(options) = value {
                let items = options
                    .iter()
                    .map(|option| {
                        let mut item = Dict::new();
                        item.insert("value", option.value.as_str());
                        item.insert("label", option.label.as_str());
                        Value::Dict(item)
                    })
                    .collect::<Vec<_>>();
                out.insert(key, items);
            }
        }
        match self {
            Frame::Hello(f) => {
                out.insert("device_id", f.device_id.as_str());
                out.insert("device_name", f.device_name.as_str());
                out.insert("app_version", f.app_version.as_str());
                opt(&mut out, "resume_after_seq", &f.resume_after_seq);
                opt(&mut out, "remote_mode", &f.remote_mode);
                opt(&mut out, "recording_seconds", &f.recording_seconds);
                out.insert("protocol", f.protocol);
            }
            Frame::Utterance(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("text", f.text.as_str());
                out.insert("captured_at", f.captured_at.as_str());
                opt(&mut out, "agent", &f.agent);
            }
            Frame::Control(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("action", f.action.as_str());
                opt(&mut out, "agent", &f.agent);
            }
            Frame::RemoteMode(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("enabled", f.enabled);
            }
            Frame::RecordingState(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("recording", f.recording);
                opt(&mut out, "recording_seconds", &f.recording_seconds);
            }
            Frame::SessionCommand(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("action", f.action.as_str());
                opt(&mut out, "project_id", &f.project_id);
                opt(&mut out, "agent", &f.agent);
            }
            Frame::Ack(f) => {
                out.insert("seq", f.seq);
                out.insert("played", f.played);
            }
            Frame::Ping { t } | Frame::Pong { t } => out.insert("t", *t),
            Frame::Welcome(f) => {
                out.insert("session_state", f.session_state.as_str());
                out.insert("server_seq", f.server_seq);
                out.insert("dropped", f.dropped);
                opt(&mut out, "resumed_from", &f.resumed_from);
                out.insert("protocol", f.protocol);
            }
            Frame::Accepted(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("relay_command_seq", f.relay_command_seq);
                out.insert("relay_command_id", f.relay_command_id.as_str());
                opt(&mut out, "agent", &f.agent);
            }
            Frame::Speech(f) => {
                out.insert("seq", f.seq);
                out.insert("kind", f.kind.as_str());
                out.insert("source", f.source.as_str());
                out.insert("text", f.text.as_str());
                opt(&mut out, "relay_command_seq", &f.relay_command_seq);
                opt(&mut out, "spoken_by", &f.spoken_by);
                opt(&mut out, "audio", &f.audio);
                opt(&mut out, "agent", &f.agent);
            }
            Frame::SpeechAudio(f) => {
                out.insert("seq", f.seq);
                out.insert("part", f.part);
                out.insert("parts", f.parts);
                out.insert("format", f.format.as_str());
                out.insert("sample_rate", f.sample_rate);
                out.insert("data", f.data.as_str());
                opt(&mut out, "last", &f.last);
                opt(&mut out, "agent", &f.agent);
            }
            Frame::SpeechControl(f) => {
                out.insert("seq", f.seq);
                out.insert("action", f.action.as_str());
                opt(&mut out, "reason", &f.reason);
                opt(&mut out, "agent", &f.agent);
            }
            Frame::Status(f) => {
                out.insert("seq", f.seq);
                out.insert("text", f.text.as_str());
                opt(&mut out, "agent", &f.agent);
            }
            Frame::Error(f) => {
                out.insert("code", f.code.as_str());
                out.insert("message", f.message.as_str());
            }
            Frame::SessionState(f) => {
                out.insert("app_running", f.app_running);
                out.insert("session", f.session.as_str());
                opt(&mut out, "project_id", &f.project_id);
                opt(&mut out, "project_name", &f.project_name);
                if let Some(projects) = &f.projects {
                    let items = projects
                        .iter()
                        .map(|entry| {
                            let mut item = Dict::new();
                            item.insert("project_id", entry.project_id.as_str());
                            item.insert("display_name", entry.display_name.as_str());
                            item.insert("availability", entry.availability.as_str());
                            Value::Dict(item)
                        })
                        .collect::<Vec<_>>();
                    out.insert("projects", items);
                }
                opt(&mut out, "error", &f.error);
                opt(&mut out, "active_agent", &f.active_agent);
                if let Some(agents) = &f.running_agents {
                    let items = agents
                        .iter()
                        .map(|slug| Value::Str(slug.clone()))
                        .collect::<Vec<_>>();
                    out.insert("running_agents", items);
                }
                if let Some(agents) = &f.agents {
                    let items = agents
                        .iter()
                        .map(|entry| {
                            let mut item = Dict::new();
                            item.insert("agent", entry.agent.as_str());
                            item.insert("running", entry.running);
                            item.insert("state", entry.state.as_str());
                            opt(&mut item, "working_on", &entry.working_on);
                            opt(&mut item, "work_style", &entry.work_style);
                            Value::Dict(item)
                        })
                        .collect::<Vec<_>>();
                    out.insert("agents", items);
                }
                opt(&mut out, "notes", &f.notes);
                opt(&mut out, "recording", &f.recording);
                opt(&mut out, "recordings", &f.recordings);
            }
            Frame::WorkspaceCommand(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("action", f.action.as_str());
                opt(&mut out, "project_id", &f.project_id);
                opt(&mut out, "ticket_id", &f.ticket_id);
            }
            Frame::WorkspaceTicket(f) => {
                out.insert("project_id", f.project_id.as_str());
                out.insert("ticket_id", f.ticket_id.as_str());
                opt(&mut out, "title", &f.title);
                opt(&mut out, "status", &f.status);
                opt(&mut out, "agent", &f.agent);
                opt(&mut out, "markdown", &f.markdown);
                opt(&mut out, "truncated", &f.truncated);
                opt(&mut out, "error", &f.error);
            }
            Frame::WorkspaceState(f) => {
                let projects = f
                    .projects
                    .iter()
                    .map(|project| {
                        let mut item = Dict::new();
                        item.insert("id", project.id.as_str());
                        item.insert("name", project.name.as_str());
                        Value::Dict(item)
                    })
                    .collect::<Vec<_>>();
                out.insert("projects", projects);
                let tickets = f
                    .tickets
                    .iter()
                    .map(|ticket| {
                        let mut item = Dict::new();
                        item.insert("id", ticket.id.as_str());
                        item.insert("title", ticket.title.as_str());
                        item.insert("status", ticket.status.as_str());
                        item.insert("project_id", ticket.project_id.as_str());
                        opt(&mut item, "agent", &ticket.agent);
                        Value::Dict(item)
                    })
                    .collect::<Vec<_>>();
                out.insert("tickets", tickets);
                opt(&mut out, "error", &f.error);
                opt(&mut out, "truncated", &f.truncated);
                opt(&mut out, "stale", &f.stale);
            }
            Frame::SettingsCommand(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("action", f.action.as_str());
                opt(&mut out, "speech_speed_percent", &f.speech_speed_percent);
                opt(&mut out, "model", &f.model);
                opt(&mut out, "effort", &f.effort);
                opt(&mut out, "sizing", &f.sizing);
                opt(&mut out, "agent", &f.agent);
                opt(&mut out, "work_style", &f.work_style);
            }
            Frame::SettingsState(f) => {
                opt(&mut out, "speech_speed_percent", &f.speech_speed_percent);
                opt(&mut out, "provider", &f.provider);
                opt(&mut out, "model", &f.model);
                opt(&mut out, "effort", &f.effort);
                opt(&mut out, "sizing", &f.sizing);
                options(&mut out, "model_options", &f.model_options);
                options(&mut out, "effort_options", &f.effort_options);
                options(&mut out, "sizing_options", &f.sizing_options);
                opt(&mut out, "error", &f.error);
            }
            Frame::Media(f) => {
                out.insert("seq", f.seq);
                out.insert("media_id", f.media_id.as_str());
                opt(&mut out, "agent", &f.agent);
                out.insert("kind", f.kind.as_str());
                out.insert("mime", f.mime.as_str());
                out.insert("filename", f.filename.as_str());
                out.insert("byte_size", f.byte_size);
                out.insert("sha256", f.sha256.as_str());
                opt(&mut out, "caption", &f.caption);
                opt(&mut out, "width", &f.width);
                opt(&mut out, "height", &f.height);
                opt(&mut out, "duration_ms", &f.duration_ms);
                opt(&mut out, "language", &f.language);
            }
            Frame::MediaChunk(f) => {
                out.insert("media_id", f.media_id.as_str());
                out.insert("part", f.part);
                out.insert("parts", f.parts);
                out.insert("data", f.data.as_str());
                opt(&mut out, "last", &f.last);
            }
            Frame::MediaAck(f) => {
                out.insert("media_id", f.media_id.as_str());
                out.insert("received", f.received);
                opt(&mut out, "reason", &f.reason);
                opt(&mut out, "next_part", &f.next_part);
            }
            Frame::NotesCommand(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("action", f.action.as_str());
                opt(&mut out, "note_id", &f.note_id);
                opt(&mut out, "format", &f.format);
                if let Some(messages) = &f.messages {
                    let items = messages
                        .iter()
                        .map(|turn| {
                            let mut item = Dict::new();
                            item.insert("role", turn.role.as_str());
                            item.insert("text", turn.text.as_str());
                            Value::Dict(item)
                        })
                        .collect::<Vec<_>>();
                    out.insert("messages", items);
                }
            }
            Frame::NotesState(f) => {
                let notes = f
                    .notes
                    .iter()
                    .map(|note| {
                        let mut item = Dict::new();
                        item.insert("id", note.id.as_str());
                        item.insert("code", note.code.as_str());
                        item.insert("title", note.title.as_str());
                        item.insert("started_at", note.started_at.as_str());
                        opt(&mut item, "duration_seconds", &note.duration_seconds);
                        item.insert("recording_state", note.recording_state.as_str());
                        opt(&mut item, "status", &note.status);
                        Value::Dict(item)
                    })
                    .collect::<Vec<_>>();
                out.insert("notes", notes);
                opt(&mut out, "error", &f.error);
                opt(&mut out, "truncated", &f.truncated);
                opt(&mut out, "stale", &f.stale);
            }
            Frame::NoteDetail(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("note_id", f.note_id.as_str());
                opt(&mut out, "summary", &f.summary);
                opt(&mut out, "has_markdown", &f.has_markdown);
                opt(&mut out, "has_transcript", &f.has_transcript);
                opt(&mut out, "error", &f.error);
            }
            Frame::NoteText(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("note_id", f.note_id.as_str());
                out.insert("format", f.format.as_str());
                opt(&mut out, "part", &f.part);
                opt(&mut out, "parts", &f.parts);
                opt(&mut out, "sha256", &f.sha256);
                opt(&mut out, "data", &f.data);
                opt(&mut out, "error", &f.error);
            }
            Frame::NoteDeleted(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("note_id", f.note_id.as_str());
                out.insert("deleted", f.deleted);
                opt(&mut out, "error", &f.error);
            }
            Frame::NoteAnswer(f) => {
                out.insert("client_id", f.client_id.as_str());
                out.insert("note_id", f.note_id.as_str());
                opt(&mut out, "text", &f.text);
                opt(&mut out, "truncated", &f.truncated);
                opt(&mut out, "error", &f.error);
            }
            Frame::RecordingOffer(f) => {
                out.insert("recording_id", f.recording_id.as_str());
                out.insert("byte_size", f.byte_size);
                out.insert("sha256", f.sha256.as_str());
                out.insert("started_at", f.started_at.as_str());
                out.insert("duration_ms", f.duration_ms);
            }
            Frame::RecordingChunk(f) => {
                out.insert("recording_id", f.recording_id.as_str());
                out.insert("part", f.part);
                out.insert("parts", f.parts);
                out.insert("data", f.data.as_str());
            }
            Frame::RecordingStatus(f) => {
                out.insert("recording_id", f.recording_id.as_str());
                out.insert("state", f.state.as_str());
                opt(&mut out, "next_part", &f.next_part);
                opt(&mut out, "note_id", &f.note_id);
                opt(&mut out, "error", &f.error);
            }
        }
        out
    }
}

// -- The field table ------------------------------------------------------------

#[derive(Clone, Copy)]
enum Kind {
    Str,
    Int,
    Bool,
    /// `session_state.running_agents`: a list of strings.
    StrList,
    /// A list of objects, each checked against its own field table:
    /// `session_state.projects` and `agents`, `workspace_state.projects` and
    /// `tickets`, the `settings_state` option lists, `notes_state.notes` and
    /// `notes_command.messages`.
    Objects(&'static Nested),
}

/// The field table of the objects inside an `Objects` list. `scope` names
/// them for `allowed_values`.
struct Nested {
    scope: &'static str,
    fields: &'static [Field],
}

struct Field {
    name: &'static str,
    kind: Kind,
    optional: bool,
}

const fn req(name: &'static str, kind: Kind) -> Field {
    Field {
        name,
        kind,
        optional: false,
    }
}

const fn opt(name: &'static str, kind: Kind) -> Field {
    Field {
        name,
        kind,
        optional: true,
    }
}

use Kind::{Bool, Int, Objects, Str, StrList};

const PROJECTS: Nested = Nested {
    scope: "project",
    fields: &[
        req("project_id", Str),
        req("display_name", Str),
        req("availability", Str),
    ],
};
const AGENTS: Nested = Nested {
    scope: "agent",
    fields: &[
        req("agent", Str),
        req("running", Bool),
        req("state", Str),
        opt("working_on", Str),
        opt("work_style", Str),
    ],
};
const WORKSPACE_PROJECTS: Nested = Nested {
    scope: "workspace_project",
    fields: &[req("id", Str), req("name", Str)],
};
const TICKETS: Nested = Nested {
    scope: "ticket",
    fields: &[
        req("id", Str),
        req("title", Str),
        req("status", Str),
        req("project_id", Str),
        opt("agent", Str),
    ],
};
const OPTIONS: Nested = Nested {
    scope: "option",
    fields: &[req("value", Str), req("label", Str)],
};

const NOTES: Nested = Nested {
    scope: "note",
    fields: &[
        req("id", Str),
        req("code", Str),
        req("title", Str),
        req("started_at", Str),
        opt("duration_seconds", Int),
        req("recording_state", Str),
        opt("status", Str),
    ],
};
const NOTE_TURNS: Nested = Nested {
    scope: "note_turn",
    fields: &[req("role", Str), req("text", Str)],
};

/// Each frame's fields in the Python dataclass order, which decides which
/// field an error names first.
fn fields(type_name: &str) -> Option<&'static [Field]> {
    Some(match type_name {
        "hello" => {
            const {
                &[
                    req("device_id", Str),
                    req("device_name", Str),
                    req("app_version", Str),
                    opt("resume_after_seq", Int),
                    opt("remote_mode", Bool),
                    opt("recording_seconds", Int),
                    req("protocol", Int),
                ]
            }
        }
        "utterance" => {
            const {
                &[
                    req("client_id", Str),
                    req("text", Str),
                    req("captured_at", Str),
                    opt("agent", Str),
                ]
            }
        }
        "control" => const { &[req("client_id", Str), req("action", Str), opt("agent", Str)] },
        "remote_mode" => const { &[req("client_id", Str), req("enabled", Bool)] },
        "recording_state" => {
            const {
                &[
                    req("client_id", Str),
                    req("recording", Bool),
                    opt("recording_seconds", Int),
                ]
            }
        }
        "session_command" => {
            const {
                &[
                    req("client_id", Str),
                    req("action", Str),
                    opt("project_id", Str),
                    opt("agent", Str),
                ]
            }
        }
        "ack" => const { &[req("seq", Int), req("played", Bool)] },
        "ping" | "pong" => const { &[req("t", Int)] },
        "welcome" => {
            const {
                &[
                    req("session_state", Str),
                    req("server_seq", Int),
                    req("dropped", Bool),
                    opt("resumed_from", Int),
                    req("protocol", Int),
                ]
            }
        }
        "accepted" => {
            const {
                &[
                    req("client_id", Str),
                    req("relay_command_seq", Int),
                    req("relay_command_id", Str),
                    opt("agent", Str),
                ]
            }
        }
        "speech" => {
            const {
                &[
                    req("seq", Int),
                    req("kind", Str),
                    req("source", Str),
                    req("text", Str),
                    opt("relay_command_seq", Int),
                    opt("spoken_by", Str),
                    opt("audio", Bool),
                    opt("agent", Str),
                ]
            }
        }
        "speech_audio" => {
            const {
                &[
                    req("seq", Int),
                    req("part", Int),
                    req("parts", Int),
                    req("format", Str),
                    req("sample_rate", Int),
                    req("data", Str),
                    opt("last", Bool),
                    opt("agent", Str),
                ]
            }
        }
        "speech_control" => {
            const {
                &[
                    req("seq", Int),
                    req("action", Str),
                    opt("reason", Str),
                    opt("agent", Str),
                ]
            }
        }
        "status" => const { &[req("seq", Int), req("text", Str), opt("agent", Str)] },
        "error" => const { &[req("code", Str), req("message", Str)] },
        "session_state" => {
            const {
                &[
                    req("app_running", Bool),
                    req("session", Str),
                    opt("project_id", Str),
                    opt("project_name", Str),
                    opt("projects", Objects(&PROJECTS)),
                    opt("error", Str),
                    opt("active_agent", Str),
                    opt("running_agents", StrList),
                    opt("agents", Objects(&AGENTS)),
                    opt("notes", Bool),
                    opt("recording", Bool),
                    opt("recordings", Bool),
                ]
            }
        }
        "workspace_command" => {
            const {
                &[
                    req("client_id", Str),
                    req("action", Str),
                    opt("project_id", Str),
                    opt("ticket_id", Str),
                ]
            }
        }
        "workspace_ticket" => {
            const {
                &[
                    req("project_id", Str),
                    req("ticket_id", Str),
                    opt("title", Str),
                    opt("status", Str),
                    opt("agent", Str),
                    opt("markdown", Str),
                    opt("truncated", Bool),
                    opt("error", Str),
                ]
            }
        }
        "workspace_state" => {
            const {
                &[
                    req("projects", Objects(&WORKSPACE_PROJECTS)),
                    req("tickets", Objects(&TICKETS)),
                    opt("error", Str),
                    opt("truncated", Bool),
                    opt("stale", Bool),
                ]
            }
        }
        "settings_command" => {
            const {
                &[
                    req("client_id", Str),
                    req("action", Str),
                    opt("speech_speed_percent", Int),
                    opt("model", Str),
                    opt("effort", Str),
                    opt("sizing", Str),
                    opt("agent", Str),
                    opt("work_style", Str),
                ]
            }
        }
        "settings_state" => {
            const {
                &[
                    opt("speech_speed_percent", Int),
                    opt("provider", Str),
                    opt("model", Str),
                    opt("effort", Str),
                    opt("sizing", Str),
                    opt("model_options", Objects(&OPTIONS)),
                    opt("effort_options", Objects(&OPTIONS)),
                    opt("sizing_options", Objects(&OPTIONS)),
                    opt("error", Str),
                ]
            }
        }
        "media" => {
            const {
                &[
                    req("seq", Int),
                    req("media_id", Str),
                    opt("agent", Str),
                    req("kind", Str),
                    req("mime", Str),
                    req("filename", Str),
                    req("byte_size", Int),
                    req("sha256", Str),
                    opt("caption", Str),
                    opt("width", Int),
                    opt("height", Int),
                    opt("duration_ms", Int),
                    opt("language", Str),
                ]
            }
        }
        "media_chunk" => {
            const {
                &[
                    req("media_id", Str),
                    req("part", Int),
                    req("parts", Int),
                    req("data", Str),
                    opt("last", Bool),
                ]
            }
        }
        "media_ack" => {
            const {
                &[
                    req("media_id", Str),
                    req("received", Bool),
                    opt("reason", Str),
                    opt("next_part", Int),
                ]
            }
        }
        "notes_command" => {
            const {
                &[
                    req("client_id", Str),
                    req("action", Str),
                    opt("note_id", Str),
                    opt("format", Str),
                    opt("messages", Objects(&NOTE_TURNS)),
                ]
            }
        }
        "notes_state" => {
            const {
                &[
                    req("notes", Objects(&NOTES)),
                    opt("error", Str),
                    opt("truncated", Bool),
                    opt("stale", Bool),
                ]
            }
        }
        "note_detail" => {
            const {
                &[
                    req("client_id", Str),
                    req("note_id", Str),
                    opt("summary", Str),
                    opt("has_markdown", Bool),
                    opt("has_transcript", Bool),
                    opt("error", Str),
                ]
            }
        }
        "note_text" => {
            const {
                &[
                    req("client_id", Str),
                    req("note_id", Str),
                    req("format", Str),
                    opt("part", Int),
                    opt("parts", Int),
                    opt("sha256", Str),
                    opt("data", Str),
                    opt("error", Str),
                ]
            }
        }
        "note_deleted" => {
            const {
                &[
                    req("client_id", Str),
                    req("note_id", Str),
                    req("deleted", Bool),
                    opt("error", Str),
                ]
            }
        }
        "note_answer" => {
            const {
                &[
                    req("client_id", Str),
                    req("note_id", Str),
                    opt("text", Str),
                    opt("truncated", Bool),
                    opt("error", Str),
                ]
            }
        }
        "recording_offer" => {
            const {
                &[
                    req("recording_id", Str),
                    req("byte_size", Int),
                    req("sha256", Str),
                    req("started_at", Str),
                    req("duration_ms", Int),
                ]
            }
        }
        "recording_chunk" => {
            const {
                &[
                    req("recording_id", Str),
                    req("part", Int),
                    req("parts", Int),
                    req("data", Str),
                ]
            }
        }
        "recording_status" => {
            const {
                &[
                    req("recording_id", Str),
                    req("state", Str),
                    opt("next_part", Int),
                    opt("note_id", Str),
                    opt("error", Str),
                ]
            }
        }
        _ => return None,
    })
}

fn allowed_values(type_name: &str, field: &str) -> Option<&'static [&'static str]> {
    Some(match (type_name, field) {
        ("control", "action") => CONTROL_ACTIONS,
        ("speech_control", "action") => SPEECH_CONTROL_ACTIONS,
        ("speech", "kind") => SPEECH_KINDS,
        ("speech", "source") => SPEECH_SOURCES,
        ("speech", "spoken_by") => SPOKEN_BY,
        ("session_command", "action") => SESSION_ACTIONS,
        ("session_state", "session") => SESSION_PHASES,
        ("speech_audio", "format") => AUDIO_FORMATS,
        ("agent", "state") => AGENT_STATES,
        ("workspace_command", "action") => WORKSPACE_ACTIONS,
        ("ticket", "status") => TICKET_STATUSES,
        ("workspace_ticket", "status") => TICKET_DETAIL_STATUSES,
        ("settings_command", "action") => SETTINGS_ACTIONS,
        ("media", "kind") => MEDIA_KINDS,
        ("notes_command", "action") => NOTES_ACTIONS,
        ("notes_command" | "note_text", "format") => NOTE_TEXT_FORMATS,
        ("note_turn", "role") => NOTE_TURN_ROLES,
        ("note", "recording_state") => NOTE_RECORDING_STATES,
        ("recording_status", "state") => RECORDING_STATES,
        _ => return None,
    })
}

fn is_uuid_field(type_name: &str, field: &str) -> bool {
    if field == "media_id" {
        return matches!(type_name, "media" | "media_chunk" | "media_ack");
    }
    if field == "recording_id" {
        return true;
    }
    field == "client_id"
        && matches!(
            type_name,
            "utterance"
                | "control"
                | "remote_mode"
                | "recording_state"
                | "session_command"
                | "accepted"
                | "workspace_command"
                | "settings_command"
                | "notes_command"
                | "note_detail"
                | "note_text"
                | "note_deleted"
                | "note_answer"
        )
}

/// Lowercase hex of 32 bytes.
fn is_sha256(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// What Python's `uuid.UUID(value)` accepts, short of the sign, whitespace
/// and underscore spellings `int(..., 16)` also allows: optional `urn:` and
/// `uuid:` prefixes and braces, hyphens anywhere, and 32 hex digits.
fn is_uuid(value: &str) -> bool {
    let value = value.replace("urn:", "").replace("uuid:", "");
    let digits: String = value
        .trim_matches(|c| c == '{' || c == '}')
        .chars()
        .filter(|&c| c != '-')
        .collect();
    digits.len() == 32 && digits.bytes().all(|byte| byte.is_ascii_hexdigit())
}

/// The type check of one value. An integer outside `i64` is refused, as the
/// Swift twin refuses it.
fn kind_matches(kind: Kind, value: &Value) -> bool {
    match kind {
        Str => matches!(value, Value::Str(_)),
        Int => matches!(value, Value::Int(_)),
        Bool => matches!(value, Value::Bool(_)),
        StrList => value
            .as_list()
            .is_some_and(|items| items.iter().all(|item| matches!(item, Value::Str(_)))),
        Objects(nested) => value.as_list().is_some_and(|items| {
            items.iter().all(|item| {
                item.as_dict()
                    .is_some_and(|entry| check_fields(nested.scope, nested.fields, entry).is_ok())
            })
        }),
    }
}

/// Every field's type and enumeration in one object of `table`.
fn check_fields(scope: &str, table: &[Field], object: &Dict) -> Result<(), FrameError> {
    for field in table {
        let value = object.get(field.name).unwrap_or(&Value::Null);
        if matches!(value, Value::Null) && field.optional {
            continue;
        }
        if !kind_matches(field.kind, value) {
            return Err(FrameError::invalid(field.name));
        }
        if let (Some(allowed), Some(text)) = (allowed_values(scope, field.name), value.as_str())
            && !allowed.contains(&text)
        {
            return Err(FrameError::invalid(field.name));
        }
        if is_uuid_field(scope, field.name) && !value.as_str().is_some_and(is_uuid) {
            return Err(FrameError::invalid(field.name));
        }
    }
    Ok(())
}

/// `_validate`: every field's type, enumerations, client ids and the audio
/// slice size.
fn validate(type_name: &str, frame: &Dict) -> Result<(), FrameError> {
    let table = fields(type_name).ok_or_else(|| FrameError::new("unknown_type", type_name))?;
    check_fields(type_name, table, frame)?;
    if type_name == "speech_audio"
        && frame
            .get("data")
            .and_then(Value::as_str)
            .is_some_and(|data| data.len() > MAX_AUDIO_DATA_BYTES)
    {
        return Err(FrameError::invalid("data"));
    }
    let int = |key: &str| match frame.get(key) {
        Some(Value::Int(number)) => Some(*number),
        _ => None,
    };
    match type_name {
        "hello" | "recording_state" => {
            if int("recording_seconds").is_some_and(|seconds| seconds < 0) {
                return Err(FrameError::invalid("recording_seconds"));
            }
        }
        "media" => {
            if !int("byte_size").is_some_and(|size| (1..=MAX_MEDIA_BYTES).contains(&size)) {
                return Err(FrameError::invalid("byte_size"));
            }
            let sha = frame
                .get("sha256")
                .and_then(Value::as_str)
                .unwrap_or_default();
            if !is_sha256(sha) {
                return Err(FrameError::invalid("sha256"));
            }
        }
        "media_chunk" | "recording_chunk" => {
            let parts = int("parts").unwrap_or_default();
            if parts <= 0 {
                return Err(FrameError::invalid("parts"));
            }
            if !int("part").is_some_and(|part| (0..parts).contains(&part)) {
                return Err(FrameError::invalid("part"));
            }
            if frame
                .get("data")
                .and_then(Value::as_str)
                .is_some_and(|data| data.len() > MAX_MEDIA_CHUNK_DATA_BYTES)
            {
                return Err(FrameError::invalid("data"));
            }
        }
        "media_ack" => {
            if int("next_part").is_some_and(|next| next < 0) {
                return Err(FrameError::invalid("next_part"));
            }
        }
        "notes_command" => validate_notes_command(frame)?,
        "note_text" => validate_note_text(frame)?,
        "recording_offer" => {
            if int("byte_size").is_none_or(|size| size < 1) {
                return Err(FrameError::invalid("byte_size"));
            }
            if !is_sha256(&frame.string("sha256")) {
                return Err(FrameError::invalid("sha256"));
            }
            if int("duration_ms").is_none_or(|duration| duration < 0) {
                return Err(FrameError::invalid("duration_ms"));
            }
        }
        "recording_status" => validate_recording_status(frame)?,
        _ => {}
    }
    Ok(())
}

/// The fields each `recording_status` state needs.
fn validate_recording_status(frame: &Dict) -> Result<(), FrameError> {
    let text = |key: &str| frame.get(key).and_then(Value::as_str).unwrap_or_default();
    let state = text("state");
    let next_part_valid = match frame.get("next_part") {
        Some(Value::Int(next)) => *next >= 0,
        _ => state != "receiving",
    };
    if !next_part_valid {
        return Err(FrameError::invalid("next_part"));
    }
    if state == "saved" && text("note_id").is_empty() {
        return Err(FrameError::invalid("note_id"));
    }
    if matches!(state, "refused" | "failed") && text("error").is_empty() {
        return Err(FrameError::invalid("error"));
    }
    Ok(())
}

/// The fields each `notes_command` action needs.
fn validate_notes_command(frame: &Dict) -> Result<(), FrameError> {
    let text = |key: &str| frame.get(key).and_then(Value::as_str).unwrap_or_default();
    let action = text("action");
    if action != "list" && text("note_id").is_empty() {
        return Err(FrameError::invalid("note_id"));
    }
    if action == "text" && text("format").is_empty() {
        return Err(FrameError::invalid("format"));
    }
    if action == "ask" {
        let turns: Vec<&Dict> = frame
            .get("messages")
            .and_then(Value::as_list)
            .unwrap_or_default()
            .iter()
            .filter_map(Value::as_dict)
            .collect();
        let asks = turns
            .last()
            .is_some_and(|turn| turn.get("role").is_some_and(|role| role.is_str("user")));
        if !asks || turns.iter().any(|turn| turn.string("text").is_empty()) {
            return Err(FrameError::invalid("messages"));
        }
    }
    Ok(())
}

/// A `note_text` is one whole part, or only an error.
fn validate_note_text(frame: &Dict) -> Result<(), FrameError> {
    let present = |key: &str| !matches!(frame.get(key), None | Some(Value::Null));
    if present("error") {
        return if ["part", "parts", "sha256", "data"].into_iter().any(present) {
            Err(FrameError::invalid("error"))
        } else {
            Ok(())
        };
    }
    let int = |key: &str| match frame.get(key) {
        Some(Value::Int(number)) => *number,
        _ => -1,
    };
    let text = |key: &str| frame.get(key).and_then(Value::as_str);
    let parts = int("parts");
    if parts <= 0 {
        return Err(FrameError::invalid("parts"));
    }
    if !(0..parts).contains(&int("part")) {
        return Err(FrameError::invalid("part"));
    }
    if !text("sha256").is_some_and(is_sha256) {
        return Err(FrameError::invalid("sha256"));
    }
    if text("data").is_none_or(|data| data.len() > MAX_MEDIA_CHUNK_DATA_BYTES) {
        return Err(FrameError::invalid("data"));
    }
    Ok(())
}

// -- Encoding -------------------------------------------------------------------

/// One canonical line (sorted keys, compact, non-ASCII as UTF-8) including the
/// trailing newline: `json.dumps(sort_keys=True, separators=(",", ":"),
/// ensure_ascii=False)`, and Swift's `[.sortedKeys, .withoutEscapingSlashes]`.
pub fn encode(frame: &Frame) -> Result<Vec<u8>, FrameError> {
    let mut object = frame.to_dict();
    validate(frame.type_name(), &object)?;
    object.insert("type", frame.type_name());
    let mut line = String::new();
    write_canonical(&mut line, &Value::Dict(object));
    if line.len() > MAX_LINE_BYTES {
        return Err(FrameError::new("line_too_long", line.len().to_string()));
    }
    let mut bytes = line.into_bytes();
    bytes.push(b'\n');
    Ok(bytes)
}

fn write_canonical(out: &mut String, value: &Value) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(flag) => out.push_str(if *flag { "true" } else { "false" }),
        Value::Int(number) => out.push_str(&number.to_string()),
        Value::Str(text) => write_string(out, text),
        Value::List(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_canonical(out, item);
            }
            out.push(']');
        }
        Value::Dict(dict) => {
            let mut entries: Vec<(&str, &Value)> = dict.iter().collect();
            // UTF-8 byte order is code point order, Python's key order.
            entries.sort_by(|left, right| left.0.cmp(right.0));
            out.push('{');
            for (index, (key, item)) in entries.into_iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_string(out, key);
                out.push(':');
                write_canonical(out, item);
            }
            out.push('}');
        }
        // No frame field is a float or an integer outside i64.
        Value::BigInt(_) | Value::Float(_) => unreachable!("frames hold no such value"),
    }
}

/// `ensure_ascii=False`: only `"`, `\` and control characters are escaped.
fn write_string(out: &mut String, text: &str) {
    out.push('"');
    for character in text.chars() {
        match character {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            control if (control as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", control as u32));
            }
            other => out.push(other),
        }
    }
    out.push('"');
}

// -- Decoding -------------------------------------------------------------------

/// Decode one line; a single trailing newline is accepted.
pub fn decode(line: &[u8]) -> Result<Frame, FrameError> {
    let body = line.strip_suffix(b"\n").unwrap_or(line);
    if body.len() > MAX_LINE_BYTES {
        return Err(FrameError::new("line_too_long", body.len().to_string()));
    }
    let Some(Value::Dict(mut object)) = json::parse_bytes(body) else {
        return Err(FrameError::new("invalid_json", ""));
    };
    let type_name = match object.get("type") {
        None => return Err(FrameError::new("missing_field", "type")),
        Some(Value::Str(name)) if fields(name).is_some() => name.clone(),
        Some(other) => return Err(FrameError::new("unknown_type", other.py_str())),
    };
    let table = fields(&type_name).unwrap_or_default();
    // An absent `protocol` is the dataclass default.
    if table.iter().any(|field| field.name == "protocol") && object.get("protocol").is_none() {
        object.insert("protocol", PROTOCOL_VERSION);
    }
    // Presence and nested shape first, field by field, as the Python twin
    // builds its keyword arguments; types after.
    for field in table {
        match (object.get(field.name), field.kind) {
            (Some(value), Objects(nested)) => check_objects_shape(field.name, value, nested)?,
            (Some(_), _) => {}
            (None, _) if field.optional => {}
            (None, _) => return Err(FrameError::new("missing_field", field.name)),
        }
    }
    validate(&type_name, &object)?;
    Ok(build(&type_name, &object))
}

/// Mirror Swift's decoder: a wrong shape is `invalid_field`, a missing key
/// `missing_field`.
fn check_objects_shape(name: &str, value: &Value, nested: &Nested) -> Result<(), FrameError> {
    if matches!(value, Value::Null) {
        return Ok(());
    }
    let items = value.as_list().ok_or_else(|| FrameError::invalid(name))?;
    for item in items {
        let entry = item.as_dict().ok_or_else(|| FrameError::invalid(name))?;
        if let Some(field) = nested
            .fields
            .iter()
            .find(|field| !field.optional && entry.get(field.name).is_none())
        {
            return Err(FrameError::new("missing_field", field.name));
        }
    }
    Ok(())
}

/// A validated object becomes its frame.
fn build(type_name: &str, object: &Dict) -> Frame {
    let s = |key: &str| {
        object
            .get(key)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string()
    };
    let os = |key: &str| object.get(key).and_then(Value::as_str).map(str::to_string);
    let int = |key: &str| match object.get(key) {
        Some(Value::Int(number)) => Some(*number),
        _ => None,
    };
    let i = |key: &str| int(key).unwrap_or_default();
    let ob = |key: &str| match object.get(key) {
        Some(Value::Bool(flag)) => Some(*flag),
        _ => None,
    };
    let b = |key: &str| ob(key).unwrap_or_default();
    // The validated objects inside an `Objects` list, each as `make` builds it.
    fn objects<T>(object: &Dict, key: &str, make: impl Fn(&Dict) -> T) -> Option<Vec<T>> {
        object
            .get(key)
            .and_then(Value::as_list)
            .map(|items| items.iter().filter_map(Value::as_dict).map(make).collect())
    }
    fn text(entry: &Dict, key: &str) -> String {
        entry
            .get(key)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string()
    }
    fn optional_text(entry: &Dict, key: &str) -> Option<String> {
        entry.get(key).and_then(Value::as_str).map(str::to_string)
    }
    let option = |entry: &Dict| SettingOption {
        value: text(entry, "value"),
        label: text(entry, "label"),
    };
    match type_name {
        "hello" => Frame::Hello(Hello {
            device_id: s("device_id"),
            device_name: s("device_name"),
            app_version: s("app_version"),
            resume_after_seq: int("resume_after_seq"),
            remote_mode: ob("remote_mode"),
            recording_seconds: int("recording_seconds"),
            protocol: i("protocol"),
        }),
        "utterance" => Frame::Utterance(Utterance {
            client_id: s("client_id"),
            text: s("text"),
            captured_at: s("captured_at"),
            agent: os("agent"),
        }),
        "control" => Frame::Control(Control {
            client_id: s("client_id"),
            action: s("action"),
            agent: os("agent"),
        }),
        "remote_mode" => Frame::RemoteMode(RemoteMode {
            client_id: s("client_id"),
            enabled: b("enabled"),
        }),
        "recording_state" => Frame::RecordingState(RecordingState {
            client_id: s("client_id"),
            recording: b("recording"),
            recording_seconds: int("recording_seconds"),
        }),
        "session_command" => Frame::SessionCommand(SessionCommand {
            client_id: s("client_id"),
            action: s("action"),
            project_id: os("project_id"),
            agent: os("agent"),
        }),
        "ack" => Frame::Ack(Ack {
            seq: i("seq"),
            played: b("played"),
        }),
        "ping" => Frame::Ping { t: i("t") },
        "pong" => Frame::Pong { t: i("t") },
        "welcome" => Frame::Welcome(Welcome {
            session_state: s("session_state"),
            server_seq: i("server_seq"),
            dropped: b("dropped"),
            resumed_from: int("resumed_from"),
            protocol: i("protocol"),
        }),
        "accepted" => Frame::Accepted(Accepted {
            client_id: s("client_id"),
            relay_command_seq: i("relay_command_seq"),
            relay_command_id: s("relay_command_id"),
            agent: os("agent"),
        }),
        "speech" => Frame::Speech(Speech {
            seq: i("seq"),
            kind: s("kind"),
            source: s("source"),
            text: s("text"),
            relay_command_seq: int("relay_command_seq"),
            spoken_by: os("spoken_by"),
            audio: ob("audio"),
            agent: os("agent"),
        }),
        "speech_audio" => Frame::SpeechAudio(SpeechAudio {
            seq: i("seq"),
            part: i("part"),
            parts: i("parts"),
            format: s("format"),
            sample_rate: i("sample_rate"),
            data: s("data"),
            last: ob("last"),
            agent: os("agent"),
        }),
        "speech_control" => Frame::SpeechControl(SpeechControl {
            seq: i("seq"),
            action: s("action"),
            reason: os("reason"),
            agent: os("agent"),
        }),
        "status" => Frame::Status(Status {
            seq: i("seq"),
            text: s("text"),
            agent: os("agent"),
        }),
        "error" => Frame::Error(ErrorFrame {
            code: s("code"),
            message: s("message"),
        }),
        "workspace_command" => Frame::WorkspaceCommand(WorkspaceCommand {
            client_id: s("client_id"),
            action: s("action"),
            project_id: os("project_id"),
            ticket_id: os("ticket_id"),
        }),
        "workspace_ticket" => Frame::WorkspaceTicket(WorkspaceTicketDetail {
            project_id: s("project_id"),
            ticket_id: s("ticket_id"),
            title: os("title"),
            status: os("status"),
            agent: os("agent"),
            markdown: os("markdown"),
            truncated: ob("truncated"),
            error: os("error"),
        }),
        "workspace_state" => Frame::WorkspaceState(WorkspaceState {
            projects: objects(object, "projects", |entry| WorkspaceProject {
                id: text(entry, "id"),
                name: text(entry, "name"),
            })
            .unwrap_or_default(),
            tickets: objects(object, "tickets", |entry| WorkspaceTicket {
                id: text(entry, "id"),
                title: text(entry, "title"),
                status: text(entry, "status"),
                project_id: text(entry, "project_id"),
                agent: optional_text(entry, "agent"),
            })
            .unwrap_or_default(),
            error: os("error"),
            truncated: ob("truncated"),
            stale: ob("stale"),
        }),
        "settings_command" => Frame::SettingsCommand(SettingsCommand {
            client_id: s("client_id"),
            action: s("action"),
            speech_speed_percent: int("speech_speed_percent"),
            model: os("model"),
            effort: os("effort"),
            sizing: os("sizing"),
            agent: os("agent"),
            work_style: os("work_style"),
        }),
        "settings_state" => Frame::SettingsState(SettingsState {
            speech_speed_percent: int("speech_speed_percent"),
            provider: os("provider"),
            model: os("model"),
            effort: os("effort"),
            sizing: os("sizing"),
            model_options: objects(object, "model_options", option),
            effort_options: objects(object, "effort_options", option),
            sizing_options: objects(object, "sizing_options", option),
            error: os("error"),
        }),
        "media" => Frame::Media(Media {
            seq: i("seq"),
            media_id: s("media_id"),
            agent: os("agent"),
            kind: s("kind"),
            mime: s("mime"),
            filename: s("filename"),
            byte_size: i("byte_size"),
            sha256: s("sha256"),
            caption: os("caption"),
            width: int("width"),
            height: int("height"),
            duration_ms: int("duration_ms"),
            language: os("language"),
        }),
        "media_chunk" => Frame::MediaChunk(MediaChunk {
            media_id: s("media_id"),
            part: i("part"),
            parts: i("parts"),
            data: s("data"),
            last: ob("last"),
        }),
        "media_ack" => Frame::MediaAck(MediaAck {
            media_id: s("media_id"),
            received: b("received"),
            reason: os("reason"),
            next_part: int("next_part"),
        }),
        "notes_command" => Frame::NotesCommand(NotesCommand {
            client_id: s("client_id"),
            action: s("action"),
            note_id: os("note_id"),
            format: os("format"),
            messages: objects(object, "messages", |entry| NoteTurn {
                role: text(entry, "role"),
                text: text(entry, "text"),
            }),
        }),
        "notes_state" => Frame::NotesState(NotesState {
            notes: objects(object, "notes", |entry| NoteEntry {
                id: text(entry, "id"),
                code: text(entry, "code"),
                title: text(entry, "title"),
                started_at: text(entry, "started_at"),
                duration_seconds: match entry.get("duration_seconds") {
                    Some(Value::Int(seconds)) => Some(*seconds),
                    _ => None,
                },
                recording_state: text(entry, "recording_state"),
                status: optional_text(entry, "status"),
            })
            .unwrap_or_default(),
            error: os("error"),
            truncated: ob("truncated"),
            stale: ob("stale"),
        }),
        "note_detail" => Frame::NoteDetail(NoteDetail {
            client_id: s("client_id"),
            note_id: s("note_id"),
            summary: os("summary"),
            has_markdown: ob("has_markdown"),
            has_transcript: ob("has_transcript"),
            error: os("error"),
        }),
        "note_text" => Frame::NoteText(NoteText {
            client_id: s("client_id"),
            note_id: s("note_id"),
            format: s("format"),
            part: int("part"),
            parts: int("parts"),
            sha256: os("sha256"),
            data: os("data"),
            error: os("error"),
        }),
        "note_deleted" => Frame::NoteDeleted(NoteDeleted {
            client_id: s("client_id"),
            note_id: s("note_id"),
            deleted: b("deleted"),
            error: os("error"),
        }),
        "note_answer" => Frame::NoteAnswer(NoteAnswer {
            client_id: s("client_id"),
            note_id: s("note_id"),
            text: os("text"),
            truncated: ob("truncated"),
            error: os("error"),
        }),
        "recording_offer" => Frame::RecordingOffer(RecordingOffer {
            recording_id: s("recording_id"),
            byte_size: i("byte_size"),
            sha256: s("sha256"),
            started_at: s("started_at"),
            duration_ms: i("duration_ms"),
        }),
        "recording_chunk" => Frame::RecordingChunk(RecordingChunk {
            recording_id: s("recording_id"),
            part: i("part"),
            parts: i("parts"),
            data: s("data"),
        }),
        "recording_status" => Frame::RecordingStatus(RecordingStatus {
            recording_id: s("recording_id"),
            state: s("state"),
            next_part: int("next_part"),
            note_id: os("note_id"),
            error: os("error"),
        }),
        _ => Frame::SessionState(SessionState {
            app_running: b("app_running"),
            session: s("session"),
            project_id: os("project_id"),
            project_name: os("project_name"),
            projects: objects(object, "projects", |entry| ProjectEntry {
                project_id: text(entry, "project_id"),
                display_name: text(entry, "display_name"),
                availability: text(entry, "availability"),
            }),
            error: os("error"),
            active_agent: os("active_agent"),
            running_agents: object
                .get("running_agents")
                .and_then(Value::as_list)
                .map(|items| {
                    items
                        .iter()
                        .filter_map(Value::as_str)
                        .map(str::to_string)
                        .collect()
                }),
            agents: objects(object, "agents", |entry| AgentEntry {
                agent: text(entry, "agent"),
                running: matches!(entry.get("running"), Some(Value::Bool(true))),
                state: text(entry, "state"),
                working_on: optional_text(entry, "working_on"),
                work_style: optional_text(entry, "work_style"),
            }),
            notes: ob("notes"),
            recording: ob("recording"),
            recordings: ob("recordings"),
        }),
    }
}

// -- Session state ----------------------------------------------------------------

/// Per-device monotonically increasing sequence for Mac-to-phone frames.
#[derive(Debug, Default)]
pub struct SeqCounter {
    pub last: i64,
}

impl SeqCounter {
    pub fn next(&mut self) -> i64 {
        self.last += 1;
        self.last
    }
}

/// Remembers the most recent `window` client ids; a duplicate does not refresh.
#[derive(Debug)]
pub struct ClientIdDeduplicator {
    window: usize,
    order: VecDeque<String>,
    seen: HashSet<String>,
}

impl Default for ClientIdDeduplicator {
    fn default() -> Self {
        Self::new(DEFAULT_DEDUP_WINDOW)
    }
}

impl ClientIdDeduplicator {
    pub fn new(window: usize) -> Self {
        Self {
            window,
            order: VecDeque::new(),
            seen: HashSet::new(),
        }
    }

    pub fn is_duplicate(&mut self, client_id: &str) -> bool {
        let key = client_id.to_lowercase();
        if self.seen.contains(&key) {
            return true;
        }
        self.seen.insert(key.clone());
        self.order.push_back(key);
        if self.order.len() > self.window
            && let Some(oldest) = self.order.pop_front()
        {
            self.seen.remove(&oldest);
        }
        false
    }
}

#[derive(Debug, PartialEq)]
pub struct Resume {
    pub frames: Vec<Frame>,
    pub dropped: bool,
    pub server_seq: i64,
}

struct Entry {
    seq: i64,
    frame: Frame,
    at: f64,
    /// Audio parts kept with a `speech` frame (RR-457).
    parts: Vec<SpeechAudio>,
}

/// Last 200 sequenced frames or five minutes, whichever is smaller, trimmed by
/// ack. Time is passed in so behaviour is deterministic.
#[derive(Default)]
pub struct ReplayBuffer {
    entries: VecDeque<Entry>,
    highest_acked: i64,
    pub server_seq: i64,
}

impl ReplayBuffer {
    pub fn record(&mut self, frame: Frame, now: f64) -> Result<(), FrameError> {
        let seq = match frame.seq() {
            Some(seq) if seq > self.server_seq => seq,
            _ => return Err(FrameError::invalid("seq")),
        };
        self.server_seq = seq;
        self.entries.push_back(Entry {
            seq,
            frame,
            at: now,
            parts: Vec::new(),
        });
        self.prune(now);
        Ok(())
    }

    /// Keep an audio part with the `speech` frame it voices. A resume replays
    /// the parts straight after that frame; they leave with it on ack or
    /// expiry and do not count towards the frame limit. False when the frame
    /// is no longer held.
    pub fn attach(&mut self, part: SpeechAudio) -> bool {
        match self
            .entries
            .iter_mut()
            .rev()
            .find(|entry| entry.seq == part.seq)
        {
            Some(entry) if matches!(entry.frame, Frame::Speech(_)) => {
                entry.parts.push(part);
                true
            }
            _ => false,
        }
    }

    pub fn ack(&mut self, seq: i64) {
        if seq > self.server_seq {
            return;
        }
        self.highest_acked = self.highest_acked.max(seq);
        let highest = self.highest_acked;
        self.entries.retain(|entry| entry.seq > highest);
    }

    /// Frames after `after` in order, and whether any missed frame is gone.
    /// `None` is a fresh connection: nothing to replay and nothing missed.
    pub fn resume(&mut self, after: Option<i64>, now: f64) -> Resume {
        self.prune(now);
        let server_seq = self.server_seq;
        let Some(after) = after else {
            return Resume {
                frames: Vec::new(),
                dropped: false,
                server_seq,
            };
        };
        if after > server_seq {
            return Resume {
                frames: Vec::new(),
                dropped: true,
                server_seq,
            };
        }
        let effective = after.max(self.highest_acked);
        let mut frames = Vec::new();
        for entry in self.entries.iter().filter(|entry| entry.seq > effective) {
            frames.push(entry.frame.clone());
            frames.extend(entry.parts.iter().cloned().map(Frame::SpeechAudio));
        }
        let first = frames.first().and_then(Frame::seq);
        let dropped = effective < server_seq && first.is_none_or(|first| first > effective + 1);
        Resume {
            frames,
            dropped,
            server_seq,
        }
    }

    fn prune(&mut self, now: f64) {
        self.entries
            .retain(|entry| now - entry.at <= REPLAY_MAX_AGE);
        while self.entries.len() > REPLAY_MAX_FRAMES {
            self.entries.pop_front();
        }
    }
}

#[cfg(test)]
mod tests {
    //! The shared vectors in tests/RelayRemoteProtocolTests/Vectors, as the
    //! Swift and Python twins read them.

    use super::*;

    fn vectors(name: &str) -> Value {
        let path = format!(
            "{}/../../tests/RelayRemoteProtocolTests/Vectors/{name}.json",
            env!("CARGO_MANIFEST_DIR")
        );
        json::parse(&std::fs::read_to_string(&path).unwrap()).unwrap()
    }

    fn list(value: &Value) -> &[Value] {
        value.as_list().unwrap()
    }

    fn field<'a>(value: &'a Value, key: &str) -> &'a Value {
        value.as_dict().unwrap().get(key).unwrap()
    }

    fn text<'a>(value: &'a Value, key: &str) -> &'a str {
        field(value, key).as_str().unwrap()
    }

    fn int(value: &Value, key: &str) -> i64 {
        field(value, key).py_int().unwrap()
    }

    fn optional_int(value: &Value, key: &str) -> Option<i64> {
        match field(value, key) {
            Value::Null => None,
            other => other.py_int(),
        }
    }

    fn phone_to_mac(frame: &Frame) -> bool {
        matches!(
            frame,
            Frame::Hello(_)
                | Frame::Utterance(_)
                | Frame::Control(_)
                | Frame::RemoteMode(_)
                | Frame::RecordingState(_)
                | Frame::SessionCommand(_)
                | Frame::Ack(_)
                | Frame::Ping { .. }
                | Frame::WorkspaceCommand(_)
                | Frame::SettingsCommand(_)
                | Frame::MediaAck(_)
                | Frame::NotesCommand(_)
                | Frame::RecordingOffer(_)
                | Frame::RecordingChunk(_)
        )
    }

    const ALL_TYPES: &[&str] = &[
        "hello",
        "utterance",
        "control",
        "remote_mode",
        "session_command",
        "ack",
        "ping",
        "welcome",
        "accepted",
        "speech",
        "speech_audio",
        "speech_control",
        "status",
        "error",
        "pong",
        "session_state",
    ];

    #[test]
    fn frame_vectors_round_trip_byte_for_byte() {
        let mut types = HashSet::new();
        for entry in list(&vectors("frames")) {
            let name = text(entry, "name");
            let line = text(entry, "line").as_bytes().to_vec();
            let frame = decode(&line).unwrap_or_else(|error| panic!("{name}: {error:?}"));
            types.insert(frame.type_name());
            assert_eq!(
                phone_to_mac(&frame),
                text(entry, "direction") == "phone_to_mac",
                "{name}"
            );
            let mut expected = line.clone();
            expected.push(b'\n');
            assert_eq!(encode(&frame).unwrap(), expected, "{name}");
            assert_eq!(decode(&expected).unwrap(), frame, "{name}");
        }
        let all: HashSet<&str> = ALL_TYPES.iter().copied().collect();
        assert_eq!(types, all);
        for name in ALL_TYPES {
            assert!(fields(name).is_some(), "{name}");
        }
    }

    /// RR-523: `agent` round-trips and may be absent; `session_state` carries
    /// the active and running agents.
    #[test]
    fn session_agent_fields_round_trip() {
        for agent in [Some("george".to_string()), None] {
            let frame = Frame::SessionCommand(SessionCommand {
                client_id: "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10".to_string(),
                action: "start".to_string(),
                project_id: Some("p".to_string()),
                agent: agent.clone(),
            });
            let line = encode(&frame).unwrap();
            assert_eq!(
                String::from_utf8_lossy(&line).contains("\"agent\""),
                agent.is_some()
            );
            assert_eq!(decode(&line).unwrap(), frame);
        }
        let frames = vectors("frames");
        let line = |name: &str| {
            list(&frames)
                .iter()
                .find(|entry| text(entry, "name") == name)
                .map(|entry| text(entry, "line").as_bytes().to_vec())
                .unwrap()
        };
        let Frame::SessionCommand(older) = decode(&line("session_command_start")).unwrap() else {
            panic!("expected session_command");
        };
        assert_eq!(older.agent, None);
        let Frame::SessionState(state) = decode(&line("session_state_ready_agents")).unwrap()
        else {
            panic!("expected session_state");
        };
        assert_eq!(state.active_agent.as_deref(), Some("george"));
        assert_eq!(
            state.running_agents,
            Some(vec!["puck".to_string(), "george".to_string()])
        );
    }

    /// RR-532: agent addressing, per-agent state, the Workspace feed and
    /// settings round-trip byte for byte, as the Swift twin reads them.
    #[test]
    fn extended_frame_vectors_round_trip_byte_for_byte() {
        let mut types = HashSet::new();
        for entry in list(&vectors("frames_extended")) {
            let name = text(entry, "name");
            let line = text(entry, "line").as_bytes().to_vec();
            let frame = decode(&line).unwrap_or_else(|error| panic!("{name}: {error:?}"));
            types.insert(frame.type_name());
            assert_eq!(
                phone_to_mac(&frame),
                text(entry, "direction") == "phone_to_mac",
                "{name}"
            );
            let mut expected = line.clone();
            expected.push(b'\n');
            assert_eq!(encode(&frame).unwrap(), expected, "{name}");
            assert_eq!(decode(&expected).unwrap(), frame, "{name}");
        }
        for name in [
            "workspace_command",
            "workspace_state",
            "workspace_ticket",
            "settings_command",
            "settings_state",
        ] {
            assert!(types.contains(name), "{name}");
        }
    }

    /// RR-532: the new fields decode, and frames without them decode as before.
    #[test]
    fn agent_workspace_and_settings_fields_decode() {
        let named = |file: &str, name: &str| {
            let entries = vectors(file);
            let line = list(&entries)
                .iter()
                .find(|entry| text(entry, "name") == name)
                .map(|entry| text(entry, "line").as_bytes().to_vec())
                .unwrap();
            decode(&line).unwrap()
        };
        let Frame::Utterance(utterance) = named("frames_extended", "utterance_agent") else {
            panic!("expected utterance");
        };
        assert_eq!(utterance.agent.as_deref(), Some("george"));
        let Frame::Utterance(older) = named("frames", "utterance") else {
            panic!("expected utterance");
        };
        assert_eq!(older.agent, None);
        let Frame::SessionState(state) = named("frames_extended", "session_state_agents") else {
            panic!("expected session_state");
        };
        let agents = state.agents.unwrap();
        assert_eq!(
            agents.iter().map(|a| a.state.as_str()).collect::<Vec<_>>(),
            ["working", "off", "playing", "listening"]
        );
        assert_eq!(agents[0].working_on.as_deref(), Some("RR-120 review"));
        assert!(!agents[1].running);
        let Frame::SessionState(plain) = named("frames", "session_state_ready_agents") else {
            panic!("expected session_state");
        };
        assert_eq!(plain.agents, None);
        let Frame::SessionCommand(general) =
            named("frames_extended", "session_command_start_general")
        else {
            panic!("expected session_command");
        };
        assert_eq!(general.project_id, None);
        let Frame::WorkspaceState(workspace) = named("frames_extended", "workspace_state") else {
            panic!("expected workspace_state");
        };
        assert_eq!(
            workspace
                .tickets
                .iter()
                .map(|t| t.agent.as_deref())
                .collect::<Vec<_>>(),
            [Some("puck"), None, Some("sky")]
        );
        assert_eq!(workspace.truncated, None);
        let Frame::WorkspaceState(truncated) =
            named("frames_extended", "workspace_state_truncated")
        else {
            panic!("expected workspace_state");
        };
        assert_eq!(truncated.truncated, Some(true));
        assert_eq!(workspace.stale, None);
        let Frame::WorkspaceState(stale) = named("frames_extended", "workspace_state_stale") else {
            panic!("expected workspace_state");
        };
        assert_eq!(stale.stale, Some(true));
        assert_eq!(stale.error, None);
        let Frame::SettingsState(unsupported) =
            named("frames_extended", "settings_state_unsupported")
        else {
            panic!("expected settings_state");
        };
        assert_eq!(
            unsupported,
            SettingsState {
                error: Some("Settings cannot be changed from the phone on this Mac yet.".into()),
                ..Default::default()
            }
        );
        let Frame::SettingsCommand(set) = named("frames_extended", "settings_command_set") else {
            panic!("expected settings_command");
        };
        assert_eq!(set.speech_speed_percent, Some(150));
        assert_eq!(set.model.as_deref(), Some("sonnet"));
        assert_eq!(set.effort, None);
    }

    /// RR-551: `get` names a ticket, and `workspace_ticket` carries its text or
    /// an error in place of it.
    #[test]
    fn workspace_ticket_vectors_decode() {
        let named = |name: &str| {
            let entries = vectors("frames_extended");
            let line = list(&entries)
                .iter()
                .find(|entry| text(entry, "name") == name)
                .map(|entry| text(entry, "line").as_bytes().to_vec())
                .unwrap();
            decode(&line).unwrap()
        };
        let Frame::WorkspaceCommand(get) = named("workspace_command_get") else {
            panic!("expected workspace_command");
        };
        assert_eq!(get.action, "get");
        assert_eq!(
            get.project_id.as_deref(),
            Some("6d23b5b1-6da7-4056-b328-7ea8167388c0")
        );
        assert_eq!(get.ticket_id.as_deref(), Some("RR-120"));
        let Frame::WorkspaceCommand(list_command) = named("workspace_command_list") else {
            panic!("expected workspace_command");
        };
        assert_eq!(
            (list_command.project_id, list_command.ticket_id),
            (None, None)
        );
        let Frame::WorkspaceTicket(ticket) = named("workspace_ticket") else {
            panic!("expected workspace_ticket");
        };
        assert_eq!(ticket.status.as_deref(), Some("in_progress"));
        assert_eq!(ticket.agent.as_deref(), Some("puck"));
        assert!(ticket.markdown.unwrap().starts_with("## Description\n"));
        assert_eq!((ticket.truncated, ticket.error), (None, None));
        let Frame::WorkspaceTicket(cut) = named("workspace_ticket_truncated") else {
            panic!("expected workspace_ticket");
        };
        assert_eq!(cut.status.as_deref(), Some("done"));
        assert_eq!(cut.truncated, Some(true));
        let Frame::WorkspaceTicket(failed) = named("workspace_ticket_error") else {
            panic!("expected workspace_ticket");
        };
        assert_eq!(
            failed.error.as_deref(),
            Some("That ticket no longer exists.")
        );
        assert_eq!((failed.markdown, failed.title), (None, None));
    }

    /// RR-588: the media frames round-trip byte for byte, as the Swift twin
    /// reads them, and take no replayable seq.
    #[test]
    fn media_frame_vectors_round_trip_byte_for_byte() {
        let mut types = HashSet::new();
        for entry in list(&vectors("frames_media")) {
            let name = text(entry, "name");
            let line = text(entry, "line").as_bytes().to_vec();
            let frame = decode(&line).unwrap_or_else(|error| panic!("{name}: {error:?}"));
            types.insert(frame.type_name());
            assert_eq!(frame.seq(), None, "{name}");
            assert_eq!(
                phone_to_mac(&frame),
                text(entry, "direction") == "phone_to_mac",
                "{name}"
            );
            let mut expected = line.clone();
            expected.push(b'\n');
            assert_eq!(encode(&frame).unwrap(), expected, "{name}");
            assert_eq!(decode(&expected).unwrap(), frame, "{name}");
        }
        let expected: HashSet<&str> = ["media", "media_chunk", "media_ack"].into_iter().collect();
        assert_eq!(types, expected);
    }

    /// RR-669: the notes frames round-trip byte for byte, as the Swift twin
    /// reads them, and take no replayable seq.
    #[test]
    fn notes_frame_vectors_round_trip_byte_for_byte() {
        let mut types = HashSet::new();
        for entry in list(&vectors("frames_notes")) {
            let name = text(entry, "name");
            let line = text(entry, "line").as_bytes().to_vec();
            let frame = decode(&line).unwrap_or_else(|error| panic!("{name}: {error:?}"));
            types.insert(frame.type_name());
            assert_eq!(frame.seq(), None, "{name}");
            assert_eq!(
                phone_to_mac(&frame),
                text(entry, "direction") == "phone_to_mac",
                "{name}"
            );
            let mut expected = line.clone();
            expected.push(b'\n');
            assert_eq!(encode(&frame).unwrap(), expected, "{name}");
            assert_eq!(decode(&expected).unwrap(), frame, "{name}");
        }
        for name in [
            "session_state",
            "notes_command",
            "notes_state",
            "note_detail",
            "note_text",
            "note_deleted",
            "note_answer",
        ] {
            assert!(types.contains(name), "{name}");
        }
    }

    /// RR-672: the recording frames round-trip byte for byte, as the Swift
    /// twin reads them, and take no replayable seq.
    #[test]
    fn recording_frame_vectors_round_trip_byte_for_byte() {
        let mut types = HashSet::new();
        for entry in list(&vectors("frames_recordings")) {
            let name = text(entry, "name");
            let line = text(entry, "line").as_bytes().to_vec();
            let frame = decode(&line).unwrap_or_else(|error| panic!("{name}: {error:?}"));
            types.insert(frame.type_name());
            assert_eq!(frame.seq(), None, "{name}");
            assert_eq!(
                phone_to_mac(&frame),
                text(entry, "direction") == "phone_to_mac",
                "{name}"
            );
            let mut expected = line.clone();
            expected.push(b'\n');
            assert_eq!(encode(&frame).unwrap(), expected, "{name}");
            assert_eq!(decode(&expected).unwrap(), frame, "{name}");
        }
        let expected: HashSet<&str> = [
            "session_state",
            "recording_offer",
            "recording_chunk",
            "recording_status",
        ]
        .into_iter()
        .collect();
        assert_eq!(types, expected);
    }

    #[test]
    fn invalid_vectors_report_shared_error_codes() {
        for entry in list(&vectors("invalid")) {
            let name = text(entry, "name");
            let error = decode(text(entry, "line").as_bytes()).expect_err(name);
            assert_eq!(error.code, text(entry, "error"), "{name}");
        }
    }

    fn utterance(limits: &Value, length: usize) -> Frame {
        Frame::Utterance(Utterance {
            client_id: text(limits, "pad_client_id").to_string(),
            text: "a".repeat(length),
            captured_at: text(limits, "captured_at").to_string(),
            agent: None,
        })
    }

    #[test]
    fn line_limit_on_encode_and_decode() {
        let limits = vectors("limits");
        let limit = int(&limits, "max_line_bytes") as usize;
        assert_eq!(limit, MAX_LINE_BYTES);
        let overhead = encode(&utterance(&limits, 0)).unwrap().len() - 1;
        let exact = encode(&utterance(&limits, limit - overhead)).unwrap();
        assert_eq!(exact.len() - 1, limit);
        decode(&exact).unwrap();
        let over = encode(&utterance(&limits, limit - overhead + 1)).unwrap_err();
        assert_eq!(over.code, "line_too_long");
        let mut longer = exact[..exact.len() - 1].to_vec();
        longer.extend_from_slice(b"a\n");
        assert_eq!(decode(&longer).unwrap_err().code, "line_too_long");
    }

    fn part(length: usize) -> Frame {
        Frame::SpeechAudio(SpeechAudio {
            seq: 46,
            part: 0,
            parts: 1,
            format: "aac".into(),
            sample_rate: 24000,
            data: "A".repeat(length),
            last: Some(true),
            agent: None,
        })
    }

    #[test]
    fn audio_data_limit_on_encode_and_decode() {
        let limit = int(&vectors("limits"), "max_audio_data_bytes") as usize;
        assert_eq!(limit, MAX_AUDIO_DATA_BYTES);
        let line = encode(&part(limit)).unwrap();
        assert!(line.len() < MAX_LINE_BYTES);
        assert_eq!(decode(&line).unwrap(), part(limit));
        assert_eq!(encode(&part(limit + 1)).unwrap_err().code, "invalid_field");
        let text = String::from_utf8(line).unwrap();
        let over = text.replacen("\"data\":\"", "\"data\":\"A", 1);
        assert_eq!(decode(over.as_bytes()).unwrap_err().code, "invalid_field");
    }

    #[test]
    fn seq_counter_is_monotonic() {
        let mut counter = SeqCounter::default();
        assert_eq!([counter.next(), counter.next(), counter.next()], [1, 2, 3]);
    }

    #[test]
    fn client_id_deduplication_vectors() {
        let vectors = vectors("dedup");
        let mut dedup = ClientIdDeduplicator::new(int(&vectors, "window") as usize);
        let seen: Vec<bool> = list(field(&vectors, "ids"))
            .iter()
            .map(|id| dedup.is_duplicate(id.as_str().unwrap()))
            .collect();
        let expected: Vec<bool> = list(field(&vectors, "expected_duplicates"))
            .iter()
            .map(Value::truthy)
            .collect();
        assert_eq!(seen, expected);
    }

    fn status(seq: i64) -> Frame {
        Frame::Status(Status {
            seq,
            text: format!("frame {seq}"),
            agent: None,
        })
    }

    fn at(step: &Value) -> f64 {
        field(step, "at").py_float().unwrap()
    }

    fn check_expectation(name: &str, result: &Resume, expect: &Value) {
        assert_eq!(result.dropped, field(expect, "dropped").truthy(), "{name}");
        assert_eq!(result.server_seq, int(expect, "server_seq"), "{name}");
    }

    #[test]
    fn replay_vectors() {
        for scenario in list(&vectors("replay")) {
            let name = text(scenario, "name");
            let mut counter = SeqCounter::default();
            let mut buffer = ReplayBuffer::default();
            for step in list(field(scenario, "steps")) {
                match text(step, "op") {
                    "send" => {
                        for _ in 0..int(step, "count") {
                            buffer.record(status(counter.next()), at(step)).unwrap();
                        }
                    }
                    "ack" => buffer.ack(int(step, "seq")),
                    _ => {
                        let result = buffer.resume(optional_int(step, "after"), at(step));
                        let expect = field(step, "expect");
                        let seqs: Vec<i64> = result.frames.iter().filter_map(Frame::seq).collect();
                        if let (Some(first), Some(last)) = (seqs.first(), seqs.last()) {
                            assert_eq!(seqs, (*first..=*last).collect::<Vec<_>>(), "{name}");
                        }
                        let range = match field(expect, "replayed_range") {
                            Value::Null => None,
                            range => Some(
                                list(range)
                                    .iter()
                                    .map(|v| v.py_int().unwrap())
                                    .collect::<Vec<_>>(),
                            ),
                        };
                        let got = seqs
                            .first()
                            .map(|first| vec![*first, *seqs.last().unwrap()]);
                        assert_eq!(got, range, "{name}");
                        check_expectation(name, &result, expect);
                    }
                }
            }
        }
    }

    #[test]
    fn audio_replay_vectors() {
        fn label(frame: &Frame) -> String {
            match frame {
                Frame::SpeechAudio(audio) => format!("audio {}.{}", audio.seq, audio.part),
                other => format!("{} {}", other.type_name(), other.seq().unwrap()),
            }
        }
        for scenario in list(&vectors("audio_replay")) {
            let name = text(scenario, "name");
            let mut counter = SeqCounter::default();
            let mut buffer = ReplayBuffer::default();
            let mut parts: std::collections::HashMap<i64, i64> = Default::default();
            for step in list(field(scenario, "steps")) {
                match text(step, "op") {
                    op @ ("speech" | "status") => {
                        let seq = counter.next();
                        let frame = if op == "speech" {
                            Frame::Speech(Speech {
                                seq,
                                kind: "final".into(),
                                source: "orchestrator".into(),
                                text: format!("frame {seq}"),
                                relay_command_seq: None,
                                spoken_by: None,
                                audio: Some(true),
                                agent: None,
                            })
                        } else {
                            status(seq)
                        };
                        buffer.record(frame, at(step)).unwrap();
                    }
                    "audio" => {
                        let seq = int(step, "seq");
                        for _ in 0..int(step, "count") {
                            let index = parts.entry(seq).or_insert(0);
                            let audio = SpeechAudio {
                                seq,
                                part: *index,
                                parts: 0,
                                format: "aac".into(),
                                sample_rate: 24000,
                                data: "AAAA".into(),
                                last: None,
                                agent: None,
                            };
                            *index += 1;
                            assert_eq!(
                                buffer.attach(audio.clone()),
                                field(step, "kept").truthy(),
                                "{name}"
                            );
                            assert!(
                                buffer.record(Frame::SpeechAudio(audio), 0.0).is_err(),
                                "{name}"
                            );
                        }
                    }
                    "ack" => buffer.ack(int(step, "seq")),
                    _ => {
                        let result = buffer.resume(optional_int(step, "after"), at(step));
                        let expect = field(step, "expect");
                        let labels: Vec<String> = result.frames.iter().map(label).collect();
                        let replayed: Vec<String> = list(field(expect, "replayed"))
                            .iter()
                            .map(|v| v.as_str().unwrap().to_string())
                            .collect();
                        assert_eq!(labels, replayed, "{name}");
                        check_expectation(name, &result, expect);
                    }
                }
            }
        }
    }

    #[test]
    fn control_characters_are_escaped_as_python_escapes_them() {
        let frame = Frame::Status(Status {
            seq: 1,
            text: "a\u{1}b\u{7f}c\u{2028}/".into(),
            agent: None,
        });
        let line = String::from_utf8(encode(&frame).unwrap()).unwrap();
        assert_eq!(
            line,
            "{\"seq\":1,\"text\":\"a\\u0001b\u{7f}c\u{2028}/\",\"type\":\"status\"}\n"
        );
    }

    #[test]
    fn client_ids_accept_the_spellings_python_accepts() {
        for good in [
            "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10",
            "3F2B8A52-6C1E-4F0A-9D57-0B7A1C2E4D10",
            "{3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10}",
            "urn:uuid:3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10",
            "3f2b8a526c1e4f0a9d570b7a1c2e4d10",
        ] {
            assert!(is_uuid(good), "{good}");
        }
        for bad in [
            "abc",
            "",
            "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d1",
            "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d1g",
        ] {
            assert!(!is_uuid(bad), "{bad}");
        }
    }

    #[test]
    fn unknown_fields_are_ignored_and_missing_protocol_defaults() {
        let frame = decode(
            br#"{"type":"hello","device_id":"d","device_name":"n","app_version":"1","pad":"x"}"#,
        )
        .unwrap();
        let Frame::Hello(hello) = frame else { panic!() };
        assert_eq!(hello.protocol, PROTOCOL_VERSION);
        assert_eq!(
            decode(br#"{"type":"ping","t":99999999999999999999}"#)
                .unwrap_err()
                .code,
            "invalid_field"
        );
        assert_eq!(decode(br#"{"type":5}"#).unwrap_err().code, "unknown_type");
        assert_eq!(decode(b"\xff").unwrap_err().code, "invalid_json");
    }
}
