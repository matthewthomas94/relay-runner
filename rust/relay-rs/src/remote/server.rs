//! Relay Remote device sessions (docs/specs/relay-remote.md, "Mac-side
//! integration"), the twin of `services/relay_remote.py`.
//!
//! Accepts the forced-command helper on a Unix socket, keys sessions by device
//! id, and reports utterances, controls, acks and speech-sink changes to its
//! host as `Event`s, in the order they happen. The host (the bridge) answers
//! with `DeviceSession` calls: speech becomes `speech` frames, followed by
//! `speech_audio` parts in the Mac's voice, and accepted utterances get their
//! `accepted` receipt.

use std::collections::{HashMap, VecDeque};
use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::io::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use super::audio::AudioPart;
use super::protocol::{
    self as proto, Accepted, ClientIdDeduplicator, Frame, FrameError, ReplayBuffer, SeqCounter,
};
use crate::json;

/// What the bridge must act on, in the order the server saw it.
#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    /// An utterance, or a control already mapped to its FIFO token. An
    /// utterance needs `DeviceSession::accept` once it is the newest command.
    Item {
        text: String,
        device_id: String,
        client_id: String,
        control: bool,
        /// RR-534: the agent slug the item is for; `None` is the focused agent.
        agent: Option<String>,
    },
    AttachSink {
        device_id: String,
    },
    DetachSink {
        device_id: String,
        reason: String,
    },
    AttachMirror {
        device_id: String,
    },
    DetachMirror {
        device_id: String,
    },
    Ack {
        device_id: String,
        seq: i64,
        played: bool,
    },
    /// RR-673: what this phone last said of its own note recording.
    Recording {
        device_id: String,
        recording: Recording,
    },
    /// A `remote_device` event for the app's StateEventBus (RR-454).
    Device {
        state: &'static str,
        device_id: String,
        device_name: String,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Recording {
    /// It has been recording, or paused, for this many seconds.
    On {
        seconds: i64,
    },
    /// It was recording when its connection ended.
    Away,
    Finished,
}

pub type Events = Arc<dyn Fn(Event) + Send + Sync>;
pub type Clock = Arc<dyn Fn() -> f64 + Send + Sync>;

/// RR-578: how long a phone that disconnected in Remote mode stays the speech
/// sink. A reply in that time waits in the replay buffer for the phone to come
/// back (a Wi-Fi blip, a reconnect); once it ends without one the sink is
/// detached and the Mac speaks, rather than replies waiting out the
/// five-minute replay window for a phone that is gone.
pub const SPEECH_GRACE_SECONDS: f64 = 15.0;

/// A control action and the FIFO token it acts as.
fn control_token(action: &str) -> &'static str {
    match action {
        "stop" => "__TTS_STOP__",
        "interrupt" => "__INTERRUPT__",
        "cancel" => "__CANCEL__",
        "play" => "__PLAY__",
        _ => "__REPLAY__",
    }
}

/// Utterance text must never be read as a bridge control (`__CANCEL__`,
/// `__VOICE_TARGET__:`, a raw `{"type":"__ORCHESTRATOR_REPLY__"}` object):
/// Python's `__[A-Z][A-Z0-9_]*__`.
fn names_a_reserved_token(text: &str) -> bool {
    let bytes = text.as_bytes();
    let in_class = |byte: u8| byte.is_ascii_uppercase() || byte.is_ascii_digit() || byte == b'_';
    (0..bytes.len().saturating_sub(4)).any(|start| {
        if !(bytes[start] == b'_'
            && bytes[start + 1] == b'_'
            && bytes[start + 2].is_ascii_uppercase())
        {
            return false;
        }
        let end = (start + 2..bytes.len())
            .find(|&index| !in_class(bytes[index]))
            .unwrap_or(bytes.len());
        // A closing `__` inside the run, after at least the first letter.
        (start + 3..end.saturating_sub(1))
            .any(|index| bytes[index] == b'_' && bytes[index + 1] == b'_')
    })
}

/// The uid of the process at the other end, from `getpeereid`.
pub fn peer_uid(stream: &UnixStream) -> io::Result<u32> {
    let mut uid: libc::uid_t = 0;
    let mut gid: libc::gid_t = 0;
    if unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(uid)
}

fn close(stream: &UnixStream) {
    let _ = stream.shutdown(std::net::Shutdown::Both);
}

struct Connection {
    id: u64,
    stream: UnixStream,
}

struct SessionState {
    conn: Option<Arc<Connection>>,
    disconnected_at: Option<f64>,
    device_name: String,
    /// RR-454: the phone's Remote mode switch. On, this session is the speech
    /// sink; off, it only mirrors Mac speech as text.
    remote_mode: bool,
    /// RR-673: the phone records a note.
    recording: bool,
    seq: SeqCounter,
    replay: ReplayBuffer,
    dedup: ClientIdDeduplicator,
    /// The receipts of the newest accepted client ids, oldest first.
    accepted: VecDeque<(String, Accepted)>,
    /// RR-534: the agent of each recent `speech` frame by seq, so its
    /// `speech_audio` parts carry the same agent.
    speech_agents: VecDeque<(i64, String)>,
}

/// Per-device state that survives reconnects: seq, replay and dedupe.
pub struct DeviceSession {
    pub device_id: String,
    clock: Clock,
    /// `SPEECH_GRACE_SECONDS`, shorter in tests.
    grace: f64,
    state: Mutex<SessionState>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl DeviceSession {
    fn new(device_id: &str, clock: Clock, grace: f64) -> Self {
        Self {
            device_id: device_id.to_string(),
            clock,
            grace,
            state: Mutex::new(SessionState {
                conn: None,
                disconnected_at: None,
                device_name: String::new(),
                remote_mode: true,
                recording: false,
                seq: SeqCounter::default(),
                replay: ReplayBuffer::default(),
                dedup: ClientIdDeduplicator::default(),
                accepted: VecDeque::new(),
                speech_agents: VecDeque::new(),
            }),
        }
    }

    /// Write a frame to the current connection; a failed write ends it.
    fn send_locked(&self, state: &mut SessionState, frame: &Frame) -> bool {
        let Some(conn) = state.conn.clone() else {
            return false;
        };
        let Ok(line) = proto::encode(frame) else {
            return false;
        };
        if (&conn.stream).write_all(&line).is_ok() {
            return true;
        }
        state.conn = None;
        state.disconnected_at = Some((self.clock)());
        close(&conn.stream);
        false
    }

    fn send(&self, frame: &Frame) -> bool {
        let mut state = lock(&self.state);
        self.send_locked(&mut state, frame)
    }

    /// Send a sequenced Mac-to-phone frame, keeping it for replay. An invalid
    /// frame is refused before it takes a seq.
    fn emit(&self, build: impl FnOnce(i64) -> Frame) -> Result<i64, FrameError> {
        let mut state = lock(&self.state);
        self.emit_locked(&mut state, build)
    }

    fn emit_locked(
        &self,
        state: &mut SessionState,
        build: impl FnOnce(i64) -> Frame,
    ) -> Result<i64, FrameError> {
        let frame = build(state.seq.last + 1);
        proto::encode(&frame)?;
        let seq = state.seq.next();
        state.replay.record(frame.clone(), (self.clock)())?;
        self.send_locked(state, &frame);
        Ok(seq)
    }

    /// Connected, or in Remote mode and disconnected within the speech grace
    /// period (RR-578). The replay window stays five minutes for everything
    /// else the phone missed.
    pub fn routable(&self) -> bool {
        let state = lock(&self.state);
        if state.conn.is_some() {
            return true;
        }
        state.remote_mode
            && state
                .disconnected_at
                .is_some_and(|at| (self.clock)() - at <= self.grace)
    }

    /// RR-578: the grace period of the disconnect at `at` ended. Unless the
    /// phone came back, or left Remote mode, meanwhile, a `stop` goes into the
    /// replay buffer, so a phone that returns later drops the replies the Mac
    /// takes over instead of playing them a second time. True when it ended.
    fn end_grace(&self, at: f64) -> bool {
        let mut state = lock(&self.state);
        if state.conn.is_some() || !state.remote_mode || state.disconnected_at != Some(at) {
            return false;
        }
        let _ = self.emit_locked(&mut state, |seq| {
            Frame::SpeechControl(proto::SpeechControl {
                seq,
                action: "stop".into(),
                reason: Some("returned_to_mac".into()),
                agent: None,
            })
        });
        true
    }

    fn is_connected(&self) -> bool {
        lock(&self.state).conn.is_some()
    }

    /// RR-534: `agent` names the agent the speech belongs to.
    #[allow(clippy::too_many_arguments)]
    pub fn speech(
        &self,
        kind: &str,
        source: &str,
        text: &str,
        relay_command_seq: Option<i64>,
        spoken_by: Option<&str>,
        audio: Option<bool>,
        agent: Option<&str>,
    ) -> Result<i64, FrameError> {
        let seq = self.emit(|seq| {
            Frame::Speech(proto::Speech {
                seq,
                kind: kind.to_string(),
                source: source.to_string(),
                text: text.to_string(),
                relay_command_seq,
                spoken_by: spoken_by.map(str::to_string),
                audio,
                agent: agent.map(str::to_string),
            })
        })?;
        if let Some(agent) = agent {
            let mut state = lock(&self.state);
            state.speech_agents.push_back((seq, agent.to_string()));
            while state.speech_agents.len() > proto::DEFAULT_DEDUP_WINDOW {
                state.speech_agents.pop_front();
            }
        }
        Ok(seq)
    }

    /// Send an audio part of the `speech` frame `seq` (RR-457). It takes no
    /// seq of its own; the replay buffer keeps it with that frame.
    pub fn speech_audio(&self, seq: i64, part: &AudioPart) -> Result<(), FrameError> {
        let mut state = lock(&self.state);
        // RR-534: a part carries the agent of the speech frame it voices.
        let agent = state
            .speech_agents
            .iter()
            .find(|(voiced, _)| *voiced == seq)
            .map(|(_, agent)| agent.clone());
        let audio = proto::SpeechAudio {
            seq,
            part: part.part,
            parts: part.parts,
            format: part.format.clone(),
            sample_rate: part.sample_rate,
            data: part.data.clone(),
            last: part.last.then_some(true),
            agent,
        };
        let frame = Frame::SpeechAudio(audio.clone());
        proto::encode(&frame)?;
        state.replay.attach(audio);
        self.send_locked(&mut state, &frame);
        Ok(())
    }

    /// RR-534: with `agent` the phone drops only that agent's earlier
    /// frames; without, every frame before it.
    pub fn speech_control(
        &self,
        action: &str,
        reason: &str,
        agent: Option<&str>,
    ) -> Result<i64, FrameError> {
        self.emit(|seq| {
            Frame::SpeechControl(proto::SpeechControl {
                seq,
                action: action.to_string(),
                reason: Some(reason.to_string()),
                agent: agent.map(str::to_string),
            })
        })
    }

    /// Send, and remember, the receipt for an accepted utterance. RR-534:
    /// `agent` names the agent whose session received it.
    pub fn accept(
        &self,
        client_id: &str,
        relay_command_seq: i64,
        relay_command_id: &str,
        agent: Option<&str>,
    ) {
        let receipt = Accepted {
            client_id: client_id.to_string(),
            relay_command_seq,
            relay_command_id: relay_command_id.to_string(),
            agent: agent.map(str::to_string),
        };
        let key = client_id.to_lowercase();
        let mut state = lock(&self.state);
        match state
            .accepted
            .iter_mut()
            .find(|(existing, _)| *existing == key)
        {
            Some(entry) => entry.1 = receipt.clone(),
            None => state.accepted.push_back((key, receipt.clone())),
        }
        while state.accepted.len() > proto::DEFAULT_DEDUP_WINDOW {
            state.accepted.pop_front();
        }
        self.send_locked(&mut state, &Frame::Accepted(receipt));
    }

    /// An `error` frame on the current connection, if there is one.
    pub fn send_error(&self, code: &str, message: &str) {
        self.send(&Frame::error(code, message));
    }

    fn accepted_for(state: &SessionState, client_id: &str) -> Option<Accepted> {
        let key = client_id.to_lowercase();
        state
            .accepted
            .iter()
            .find(|(existing, _)| *existing == key)
            .map(|(_, receipt)| receipt.clone())
    }

    fn is_current(&self, conn: &Connection) -> bool {
        lock(&self.state)
            .conn
            .as_ref()
            .is_some_and(|current| current.id == conn.id)
    }
}

pub struct Server {
    path: PathBuf,
    events: Events,
    clock: Clock,
    peer_uid: fn(&UnixStream) -> io::Result<u32>,
    /// Set by the bridge while its loop consumes items; no loop, no session.
    attached: AtomicBool,
    closed: AtomicBool,
    next_connection: AtomicU64,
    sessions: Mutex<HashMap<String, Arc<DeviceSession>>>,
    /// `SPEECH_GRACE_SECONDS` for sessions created from now on.
    speech_grace: Mutex<f64>,
    me: Weak<Server>,
}

impl Server {
    pub fn new(path: &Path, events: Events, clock: Clock) -> Arc<Self> {
        Arc::new_cyclic(|me| Self {
            path: path.to_path_buf(),
            events,
            clock,
            peer_uid,
            attached: AtomicBool::new(false),
            closed: AtomicBool::new(false),
            next_connection: AtomicU64::new(1),
            sessions: Mutex::new(HashMap::new()),
            speech_grace: Mutex::new(SPEECH_GRACE_SECONDS),
            me: me.clone(),
        })
    }

    /// Tests: a shorter speech grace period for sessions created afterwards.
    #[cfg(test)]
    fn set_speech_grace(&self, seconds: f64) {
        *lock(&self.speech_grace) = seconds;
    }

    pub fn set_attached(&self, attached: bool) {
        self.attached.store(attached, Ordering::SeqCst);
    }

    fn attached(&self) -> bool {
        self.attached.load(Ordering::SeqCst)
    }

    fn session_state(&self) -> &'static str {
        if self.attached() { "running" } else { "idle" }
    }

    /// Bind the socket owner-only and accept connections on a thread.
    pub fn start(self: &Arc<Self>) -> io::Result<()> {
        let _ = std::fs::remove_file(&self.path);
        let listener = UnixListener::bind(&self.path)?;
        std::fs::set_permissions(&self.path, std::fs::Permissions::from_mode(0o600))?;
        let server = Arc::clone(self);
        std::thread::Builder::new()
            .name("relay-remote-accept".into())
            .spawn(move || server.accept_loop(listener))?;
        Ok(())
    }

    /// Stop accepting, end every connection, detach every device and remove
    /// the socket.
    pub fn close(&self) {
        if self.closed.swap(true, Ordering::SeqCst) {
            return;
        }
        // Wake the blocking accept so its thread sees `closed`.
        let _ = UnixStream::connect(&self.path);
        let sessions: Vec<Arc<DeviceSession>> = lock(&self.sessions).values().cloned().collect();
        for session in sessions {
            if let Some(conn) = lock(&session.state).conn.take() {
                close(&conn.stream);
            }
            self.emit(Event::DetachSink {
                device_id: session.device_id.clone(),
                reason: "closed".into(),
            });
            self.emit(Event::DetachMirror {
                device_id: session.device_id.clone(),
            });
        }
        let _ = std::fs::remove_file(&self.path);
    }

    pub fn session(&self, device_id: &str) -> Option<Arc<DeviceSession>> {
        lock(&self.sessions).get(device_id).cloned()
    }

    fn emit(&self, event: Event) {
        (self.events)(event);
    }

    fn accept_loop(self: Arc<Self>, listener: UnixListener) {
        for stream in listener.incoming() {
            if self.closed.load(Ordering::SeqCst) {
                return;
            }
            let Ok(stream) = stream else {
                continue;
            };
            let server = Arc::clone(&self);
            let spawned = std::thread::Builder::new()
                .name("relay-remote-conn".into())
                .spawn(move || server.serve(stream));
            if spawned.is_err() {
                eprintln!("[relay_remote] Could not start a connection thread");
            }
        }
    }

    fn serve(self: Arc<Self>, stream: UnixStream) {
        let uid = (self.peer_uid)(&stream).ok();
        if uid != Some(unsafe { libc::getuid() }) {
            eprintln!("[relay_remote] Refused connection from another user");
            close(&stream);
            return;
        }
        let conn = Arc::new(Connection {
            id: self.next_connection.fetch_add(1, Ordering::SeqCst),
            stream,
        });
        let mut session: Option<Arc<DeviceSession>> = None;
        let _ = self.read_frames(&conn, &mut session);
        if let Some(session) = &session {
            self.disconnected(session, &conn);
        }
        close(&conn.stream);
    }

    /// The connection's lines until it ends, fails, is replaced or is closed.
    fn read_frames(
        &self,
        conn: &Arc<Connection>,
        session: &mut Option<Arc<DeviceSession>>,
    ) -> io::Result<()> {
        let mut reader = BufReader::new(&conn.stream);
        let mut identified: Option<String> = None;
        while !self.closed.load(Ordering::SeqCst) {
            let mut line = read_line(&mut reader, proto::MAX_LINE_BYTES + 1)?;
            if line.is_empty() {
                return Ok(());
            }
            if !line.ends_with(b"\n") && line.len() > proto::MAX_LINE_BYTES {
                self.reply(
                    conn,
                    session.as_deref(),
                    "line_too_long",
                    "Frame exceeds 64 KiB",
                )?;
                while !line.is_empty() && !line.ends_with(b"\n") {
                    line = read_line(&mut reader, proto::MAX_LINE_BYTES + 1)?;
                }
                continue;
            }
            if session.is_none() && identified.is_none() {
                // The forced-command helper opens with `identify`; the device
                // id comes from the authorized_keys line sshd matched.
                if let Some(identity) = parse_identify(&line) {
                    if identity
                        .get("command")
                        .is_some_and(|command| command.is_str("status"))
                    {
                        let probe = Frame::Status(proto::Status {
                            seq: 0,
                            text: self.session_state().to_string(),
                            agent: None,
                        });
                        if let Ok(line) = proto::encode(&probe) {
                            (&conn.stream).write_all(&line)?;
                        }
                        return Ok(());
                    }
                    identified = identity
                        .get("device_id")
                        .and_then(json::Value::as_str)
                        .map(str::to_string);
                    continue;
                }
            }
            let frame = match proto::decode(&line) {
                Ok(frame) => frame,
                Err(error) => {
                    self.reply(conn, session.as_deref(), error.code, "Frame rejected")?;
                    continue;
                }
            };
            let Some(current) = session.clone() else {
                if let (Some(identified), Frame::Hello(hello)) = (&identified, &frame)
                    && hello.device_id != *identified
                {
                    self.reply(conn, None, "unsupported_protocol", "Unsupported hello")?;
                    return Ok(());
                }
                match self.hello(conn, frame)? {
                    Some(new) => *session = Some(new),
                    None => return Ok(()),
                }
                continue;
            };
            if !current.is_current(conn) {
                return Ok(()); // Replaced by a newer connection for this device.
            }
            self.handle(&current, frame);
        }
        Ok(())
    }

    fn disconnected(&self, session: &Arc<DeviceSession>, conn: &Connection) {
        let (remote_mode, recording, at) = {
            let mut state = lock(&session.state);
            match &state.conn {
                Some(current) if current.id == conn.id => {
                    state.conn = None;
                    state.disconnected_at = Some((self.clock)());
                }
                Some(_) => return, // Replaced by a newer connection for this device.
                None => {}
            }
            (state.remote_mode, state.recording, state.disconnected_at)
        };
        if recording {
            self.emit(Event::Recording {
                device_id: session.device_id.clone(),
                recording: Recording::Away,
            });
        }
        // In Remote mode the sink keeps buffering for the grace period. With
        // the mode off there is no sink, and the text mirror ends now.
        if !remote_mode {
            self.emit(Event::DetachMirror {
                device_id: session.device_id.clone(),
            });
        } else if let Some(at) = at {
            self.schedule_grace_end(session, at);
        }
        self.post(session, "disconnected");
    }

    /// RR-578: once the grace period of this disconnect ends without the
    /// phone back, detach its sink, so the speech service returns the replies
    /// it did not play to the Mac's queue and speaks them now.
    fn schedule_grace_end(&self, session: &Arc<DeviceSession>, at: f64) {
        let server = self.me.clone();
        let session = Arc::clone(session);
        let spawned = std::thread::Builder::new()
            .name("relay-remote-grace".into())
            .spawn(move || {
                std::thread::sleep(Duration::from_secs_f64(session.grace.max(0.0)));
                let Some(server) = server.upgrade() else {
                    return;
                };
                if server.closed.load(Ordering::SeqCst) || !session.end_grace(at) {
                    return;
                }
                server.emit(Event::DetachSink {
                    device_id: session.device_id.clone(),
                    reason: "grace_expired".into(),
                });
                // A phone that came back while the sink was being detached
                // attached it first: attach it again so it stays the sink.
                if session.is_connected() && lock(&session.state).remote_mode {
                    server.emit(Event::AttachSink {
                        device_id: session.device_id.clone(),
                    });
                }
            });
        if spawned.is_err() {
            eprintln!("[relay_remote] Could not start the speech grace timer");
        }
    }

    /// An `error` frame: through the session once there is one, otherwise
    /// straight to the connection, where a failed write ends it.
    fn reply(
        &self,
        conn: &Connection,
        session: Option<&DeviceSession>,
        code: &str,
        message: &str,
    ) -> io::Result<()> {
        let frame = Frame::error(code, message);
        match session {
            Some(session) => {
                session.send(&frame);
                Ok(())
            }
            None => match proto::encode(&frame) {
                Ok(line) => (&conn.stream).write_all(&line),
                Err(_) => Ok(()),
            },
        }
    }

    fn hello(
        &self,
        conn: &Arc<Connection>,
        frame: Frame,
    ) -> io::Result<Option<Arc<DeviceSession>>> {
        let Frame::Hello(hello) = frame else {
            self.reply(
                conn,
                None,
                "hello_required",
                "The first frame must be hello",
            )?;
            return Ok(None);
        };
        if hello.protocol != proto::PROTOCOL_VERSION || hello.device_id.is_empty() {
            self.reply(conn, None, "unsupported_protocol", "Unsupported hello")?;
            return Ok(None);
        }
        let session = Arc::clone(
            lock(&self.sessions)
                .entry(hello.device_id.clone())
                .or_insert_with(|| {
                    Arc::new(DeviceSession::new(
                        &hello.device_id,
                        Arc::clone(&self.clock),
                        *lock(&self.speech_grace),
                    ))
                }),
        );
        {
            let mut state = lock(&session.state);
            if let Some(previous) = state.conn.replace(Arc::clone(conn)) {
                close(&previous.stream);
            }
            let resume = state.replay.resume(hello.resume_after_seq, (self.clock)());
            let welcome = Frame::Welcome(proto::Welcome {
                session_state: self.session_state().to_string(),
                server_seq: resume.server_seq,
                dropped: resume.dropped,
                resumed_from: hello.resume_after_seq,
                protocol: proto::PROTOCOL_VERSION,
            });
            session.send_locked(&mut state, &welcome);
            for missed in &resume.frames {
                session.send_locked(&mut state, missed);
            }
            // A phone that has seen further than this bridge (Relay Runner
            // restarted) has been told to start again by the welcome above;
            // carry on numbering above what it saw, so a new reply never
            // reuses the seq of one already in its chat.
            if let Some(after) = hello
                .resume_after_seq
                .filter(|&after| after > state.seq.last)
            {
                state.seq.last = after;
                state.replay.server_seq = after;
            }
            state.device_name = hello.device_name.clone();
        }
        // Before the sink, so nothing is sent to be heard in between. A phone
        // that is back without a recording has finished the one it had.
        self.set_recording(&session, hello.recording_seconds);
        // A phone built before the switch existed always drove the turn.
        self.set_remote_mode(&session, hello.remote_mode.unwrap_or(true));
        Ok(Some(session))
    }

    /// On: the device is the speech sink. Off: Kokoro speaks, the device shows text.
    fn set_remote_mode(&self, session: &DeviceSession, enabled: bool) {
        lock(&session.state).remote_mode = enabled;
        let device_id = session.device_id.clone();
        if enabled {
            self.emit(Event::AttachSink { device_id });
        } else {
            self.emit(Event::DetachSink {
                device_id: device_id.clone(),
                reason: "remote_mode_off".into(),
            });
            self.emit(Event::AttachMirror { device_id });
        }
        self.post(session, if enabled { "active" } else { "inactive" });
    }

    /// `seconds` is how long the phone's recording has run, if it has one.
    fn set_recording(&self, session: &DeviceSession, seconds: Option<i64>) {
        lock(&session.state).recording = seconds.is_some();
        self.emit(Event::Recording {
            device_id: session.device_id.clone(),
            recording: seconds.map_or(Recording::Finished, |seconds| Recording::On { seconds }),
        });
    }

    fn post(&self, session: &DeviceSession, state: &'static str) {
        let device_name = lock(&session.state).device_name.clone();
        self.emit(Event::Device {
            state,
            device_id: session.device_id.clone(),
            device_name,
        });
    }

    fn handle(&self, session: &DeviceSession, frame: Frame) {
        match frame {
            Frame::Ping { t } => {
                session.send(&Frame::Pong { t });
            }
            Frame::Ack(ack) => {
                lock(&session.state).replay.ack(ack.seq);
                self.emit(Event::Ack {
                    device_id: session.device_id.clone(),
                    seq: ack.seq,
                    played: ack.played,
                });
            }
            Frame::RemoteMode(mode) => {
                let duplicate = lock(&session.state).dedup.is_duplicate(&mode.client_id);
                if !duplicate {
                    self.set_remote_mode(session, mode.enabled);
                }
            }
            Frame::RecordingState(state) => {
                let duplicate = lock(&session.state).dedup.is_duplicate(&state.client_id);
                if !duplicate {
                    let seconds = state.recording_seconds.unwrap_or(0);
                    self.set_recording(session, state.recording.then_some(seconds));
                }
            }
            Frame::Utterance(_) | Frame::Control(_) => self.submit(session, frame),
            other => {
                session.send(&Frame::error(
                    "unexpected_frame",
                    &format!("Unexpected {}", other.type_name()),
                ));
            }
        }
    }

    fn submit(&self, session: &DeviceSession, frame: Frame) {
        if !self.attached() {
            session.send(&Frame::error(
                "no_session",
                "Relay Runner is not running a session",
            ));
            return;
        }
        let agent = match &frame {
            Frame::Utterance(utterance) => utterance.agent.as_deref(),
            Frame::Control(control) => control.agent.as_deref(),
            _ => None,
        };
        // RR-534: the Mac refuses an agent it does not run.
        let agent =
            match agent.map(|slug| (slug, relay_services::command_actions::known_agent(slug))) {
                None => None,
                Some((_, Some(known))) => Some(known.to_string()),
                Some((slug, None)) => {
                    session.send(&Frame::error(
                        "unknown_agent",
                        &format!("Relay Runner has no agent '{slug}'"),
                    ));
                    return;
                }
            };
        let (client_id, item) = match &frame {
            Frame::Utterance(utterance) => {
                let text = json::py_strip(&utterance.text);
                if text.is_empty() || names_a_reserved_token(text) {
                    session.send(&Frame::error(
                        "invalid_utterance",
                        "Utterance text rejected",
                    ));
                    return;
                }
                (utterance.client_id.clone(), (text.to_string(), false))
            }
            Frame::Control(control) => (
                control.client_id.clone(),
                (control_token(&control.action).to_string(), true),
            ),
            _ => return,
        };
        {
            let mut state = lock(&session.state);
            if state.dedup.is_duplicate(&client_id) {
                // A retry after reconnect: re-send its receipt, or let the
                // pending one arrive on this connection. Never queue twice.
                if let Some(receipt) = DeviceSession::accepted_for(&state, &client_id) {
                    session.send_locked(&mut state, &Frame::Accepted(receipt));
                }
                return;
            }
        }
        self.emit(Event::Item {
            text: item.0,
            device_id: session.device_id.clone(),
            client_id,
            control: item.1,
            agent,
        });
    }
}

fn parse_identify(line: &[u8]) -> Option<json::Dict> {
    match json::parse_bytes(line)? {
        json::Value::Dict(object)
            if object
                .get("type")
                .is_some_and(|kind| kind.is_str("identify"))
                && object
                    .get("device_id")
                    .and_then(json::Value::as_str)
                    .is_some() =>
        {
            Some(object)
        }
        _ => None,
    }
}

/// Python's `readline(limit)`: up to and including a newline, at most
/// `limit` bytes, and whatever is left at the end of the stream.
fn read_line(reader: &mut impl BufRead, limit: usize) -> io::Result<Vec<u8>> {
    let mut line = Vec::new();
    while line.len() < limit {
        let available = match reader.fill_buf() {
            Ok(available) => available,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        };
        if available.is_empty() {
            break;
        }
        let window = &available[..available.len().min(limit - line.len())];
        if let Some(position) = window.iter().position(|&byte| byte == b'\n') {
            line.extend_from_slice(&window[..=position]);
            reader.consume(position + 1);
            return Ok(line);
        }
        let taken = window.len();
        line.extend_from_slice(window);
        reader.consume(taken);
    }
    Ok(line)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    #[test]
    fn reserved_tokens_match_the_python_pattern() {
        for reserved in [
            "__CANCEL__",
            "please run __VOICE_TARGET__:x",
            "a __A__ b",
            "__A1_B__",
            "x__ORCHESTRATOR_REPLY__",
        ] {
            assert!(names_a_reserved_token(reserved), "{reserved}");
        }
        for plain in [
            "__a__",
            "____",
            "__1A__",
            "__A_",
            "_A__",
            "snake_case__name",
            "__A",
            "hello",
            "",
        ] {
            assert!(!names_a_reserved_token(plain), "{plain}");
        }
    }

    #[test]
    fn read_line_follows_python_readline() {
        let mut reader = BufReader::with_capacity(4, &b"abc\ndefghij\nkl"[..]);
        assert_eq!(read_line(&mut reader, 6).unwrap(), b"abc\n");
        assert_eq!(read_line(&mut reader, 6).unwrap(), b"defghi");
        assert_eq!(read_line(&mut reader, 6).unwrap(), b"j\n");
        assert_eq!(read_line(&mut reader, 6).unwrap(), b"kl");
        assert_eq!(read_line(&mut reader, 6).unwrap(), b"");
    }

    struct Harness {
        server: Arc<Server>,
        events: mpsc::Receiver<Event>,
        /// RR-673: `Event::Recording`, which every hello sends, kept apart.
        recordings: mpsc::Receiver<Recording>,
        path: PathBuf,
        _folder: tempfolder::Folder,
    }

    mod tempfolder {
        pub struct Folder(pub std::path::PathBuf);
        impl Folder {
            pub fn new() -> Self {
                use std::sync::atomic::{AtomicU64, Ordering};
                static COUNTER: AtomicU64 = AtomicU64::new(0);
                // A short path: sun_path holds 104 bytes.
                let path = std::path::PathBuf::from(format!(
                    "/tmp/rr-remote-{}-{}",
                    std::process::id(),
                    COUNTER.fetch_add(1, Ordering::SeqCst)
                ));
                std::fs::create_dir_all(&path).unwrap();
                Self(path)
            }
        }
        impl Drop for Folder {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
    }

    impl Harness {
        fn new(attached: bool) -> Self {
            Self::with(attached, Arc::new(|| 0.0), SPEECH_GRACE_SECONDS)
        }

        fn with(attached: bool, clock: Clock, grace: f64) -> Self {
            let folder = tempfolder::Folder::new();
            let path = folder.0.join("remote.sock");
            let (sender, events) = mpsc::channel();
            let (recorder, recordings) = mpsc::channel();
            let senders = Mutex::new((sender, recorder));
            let server = Server::new(
                &path,
                Arc::new(move |event| {
                    let senders = lock(&senders);
                    if let Event::Recording { recording, .. } = event {
                        let _ = senders.1.send(recording);
                    } else {
                        let _ = senders.0.send(event);
                    }
                }),
                clock,
            );
            server.set_speech_grace(grace);
            server.set_attached(attached);
            server.start().unwrap();
            Self {
                server,
                events,
                recordings,
                path,
                _folder: folder,
            }
        }

        fn connect(&self) -> Device {
            let stream = UnixStream::connect(&self.path).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            Device {
                reader: BufReader::new(stream.try_clone().unwrap()),
                stream,
            }
        }

        fn event(&self) -> Event {
            self.events.recv_timeout(Duration::from_secs(5)).unwrap()
        }

        fn recording(&self) -> Recording {
            self.recordings
                .recv_timeout(Duration::from_secs(5))
                .unwrap()
        }
    }

    impl Drop for Harness {
        fn drop(&mut self) {
            self.server.close();
        }
    }

    struct Device {
        stream: UnixStream,
        reader: BufReader<UnixStream>,
    }

    impl Device {
        fn send(&mut self, line: &str) {
            self.stream
                .write_all(format!("{line}\n").as_bytes())
                .unwrap();
        }

        fn line(&mut self) -> String {
            let mut line = String::new();
            self.reader.read_line(&mut line).unwrap();
            line
        }
    }

    const HELLO: &str = r#"{"app_version":"0.1","device_id":"D1","device_name":"iPhone","protocol":1,"type":"hello"}"#;
    const CLIENT: &str = "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10";

    #[test]
    fn hello_welcomes_and_attaches_a_sink() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        assert_eq!(
            device.line(),
            "{\"dropped\":false,\"protocol\":1,\"server_seq\":0,\"session_state\":\"running\",\"type\":\"welcome\"}\n"
        );
        assert_eq!(
            harness.event(),
            Event::AttachSink {
                device_id: "D1".into()
            }
        );
        assert_eq!(
            harness.event(),
            Event::Device {
                state: "active",
                device_id: "D1".into(),
                device_name: "iPhone".into()
            }
        );
    }

    #[test]
    fn utterances_are_items_once_and_receipts_are_resent() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        let utterance = format!(
            r#"{{"captured_at":"t","client_id":"{CLIENT}","text":"  hello there ","type":"utterance"}}"#
        );
        device.send(&utterance);
        assert_eq!(
            harness.event(),
            Event::Item {
                text: "hello there".into(),
                device_id: "D1".into(),
                client_id: CLIENT.into(),
                control: false,
                agent: None
            }
        );
        let session = harness.server.session("D1").unwrap();
        session.accept(CLIENT, 7, "cmd-7", None);
        let receipt = format!(
            "{{\"client_id\":\"{CLIENT}\",\"relay_command_id\":\"cmd-7\",\"relay_command_seq\":7,\"type\":\"accepted\"}}\n"
        );
        assert_eq!(device.line(), receipt);
        // A retry, even with the id in another case, only re-sends the receipt.
        device.send(&utterance.replace(CLIENT, &CLIENT.to_uppercase()));
        assert_eq!(device.line(), receipt);
        assert!(
            harness
                .events
                .recv_timeout(Duration::from_millis(200))
                .is_err()
        );
    }

    /// RR-534: an utterance or control naming an agent carries it to the
    /// bridge, and one naming an agent the Mac does not run is refused.
    #[test]
    fn agent_tagged_items_carry_their_agent() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        device.send(&format!(
            r#"{{"agent":"george","captured_at":"t","client_id":"{CLIENT}","text":"hello","type":"utterance"}}"#
        ));
        assert_eq!(
            harness.event(),
            Event::Item {
                text: "hello".into(),
                device_id: "D1".into(),
                client_id: CLIENT.into(),
                control: false,
                agent: Some("george".into())
            }
        );
        let control = "9a1d6e47-2b83-4c55-8e0f-5d3c7b9a1e22";
        device.send(&format!(
            r#"{{"action":"stop","agent":"isabella","client_id":"{control}","type":"control"}}"#
        ));
        assert_eq!(
            harness.event(),
            Event::Item {
                text: "__TTS_STOP__".into(),
                device_id: "D1".into(),
                client_id: control.into(),
                control: true,
                agent: Some("isabella".into())
            }
        );
        let unknown = "1b2c3d4e-5f60-4718-8a9b-0c1d2e3f4a5b";
        device.send(&format!(
            r#"{{"agent":"oberon","captured_at":"t","client_id":"{unknown}","text":"hi","type":"utterance"}}"#
        ));
        assert_eq!(
            device.line(),
            "{\"code\":\"unknown_agent\",\"message\":\"Relay Runner has no agent 'oberon'\",\"type\":\"error\"}\n"
        );
        assert!(
            harness
                .events
                .recv_timeout(Duration::from_millis(200))
                .is_err()
        );
    }

    /// RR-534: receipts, speech, its audio and scoped stops name their agent.
    #[test]
    fn outbound_frames_carry_their_agent() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        let session = harness.server.session("D1").unwrap();
        session.accept(CLIENT, 7, "cmd-7", Some("george"));
        assert_eq!(
            device.line(),
            format!(
                "{{\"agent\":\"george\",\"client_id\":\"{CLIENT}\",\"relay_command_id\":\"cmd-7\",\"relay_command_seq\":7,\"type\":\"accepted\"}}\n"
            )
        );
        let seq = session
            .speech(
                "final",
                "orchestrator",
                "done",
                Some(7),
                Some("phone"),
                Some(true),
                Some("george"),
            )
            .unwrap();
        assert!(
            device
                .line()
                .starts_with("{\"agent\":\"george\",\"audio\":true,")
        );
        let part = AudioPart {
            part: 0,
            parts: 1,
            format: "aac".into(),
            sample_rate: 24000,
            data: "AAAA".into(),
            last: true,
        };
        session.speech_audio(seq, &part).unwrap();
        assert!(device.line().starts_with("{\"agent\":\"george\",\"data\":"));
        session
            .speech_control("stop", "user_stop", Some("george"))
            .unwrap();
        assert_eq!(
            device.line(),
            "{\"action\":\"stop\",\"agent\":\"george\",\"reason\":\"user_stop\",\"seq\":2,\"type\":\"speech_control\"}\n"
        );
    }

    #[test]
    fn speech_is_sequenced_and_replayed_after_reconnect() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        let session = harness.server.session("D1").unwrap();
        assert_eq!(
            session.speech(
                "final",
                "orchestrator",
                "one",
                Some(3),
                Some("phone"),
                None,
                None
            ),
            Ok(1)
        );
        assert_eq!(
            device.line(),
            "{\"kind\":\"final\",\"relay_command_seq\":3,\"seq\":1,\"source\":\"orchestrator\",\"spoken_by\":\"phone\",\"text\":\"one\",\"type\":\"speech\"}\n"
        );
        assert_eq!(
            session
                .speech("shout", "orchestrator", "bad", None, None, None, None)
                .unwrap_err()
                .code,
            "invalid_field"
        );
        drop(device);
        // The clock is frozen, so the disconnected session stays routable.
        while lock(&session.state).conn.is_some() {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(session.routable());
        assert_eq!(session.speech_control("stop", "superseded", None), Ok(2));
        let mut again = harness.connect();
        again.send(&HELLO.replace("\"protocol\"", "\"resume_after_seq\":1,\"protocol\""));
        assert_eq!(
            again.line(),
            "{\"dropped\":false,\"protocol\":1,\"resumed_from\":1,\"server_seq\":2,\"session_state\":\"running\",\"type\":\"welcome\"}\n"
        );
        assert_eq!(
            again.line(),
            "{\"action\":\"stop\",\"reason\":\"superseded\",\"seq\":2,\"type\":\"speech_control\"}\n"
        );
    }

    /// RR-673: the phone's recording is reported on change, when the phone
    /// goes away, and from the next hello, which also says when it is over.
    #[test]
    fn a_phones_recording_is_reported_on_change_and_across_reconnects() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        assert_eq!(harness.recording(), Recording::Finished);
        let state = format!(
            r#"{{"client_id":"{CLIENT}","recording":true,"recording_seconds":3,"type":"recording_state"}}"#
        );
        device.send(&state);
        // A retry of the same frame changes nothing.
        device.send(&state);
        assert_eq!(harness.recording(), Recording::On { seconds: 3 });
        drop(device);
        assert_eq!(harness.recording(), Recording::Away);

        let mut again = harness.connect();
        again.send(&HELLO.replace("\"protocol\"", "\"recording_seconds\":61,\"protocol\""));
        again.line();
        assert_eq!(harness.recording(), Recording::On { seconds: 61 });
        drop(again);
        assert_eq!(harness.recording(), Recording::Away);

        let mut back = harness.connect();
        back.send(HELLO);
        back.line();
        assert_eq!(harness.recording(), Recording::Finished);
        drop(back);
        assert!(
            harness
                .recordings
                .recv_timeout(Duration::from_millis(200))
                .is_err()
        );
    }

    fn disconnected_event() -> Event {
        Event::Device {
            state: "disconnected",
            device_id: "D1".into(),
            device_name: "iPhone".into(),
        }
    }

    /// RR-578: a phone that does not come back within the grace period stops
    /// being the sink, and on its return drops what the Mac took over.
    #[test]
    fn a_phone_gone_past_the_grace_period_is_detached_and_told_to_stop() {
        let harness = Harness::with(true, Arc::new(|| 0.0), 0.05);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        let session = harness.server.session("D1").unwrap();
        assert_eq!(
            session.speech(
                "final",
                "orchestrator",
                "one",
                Some(3),
                Some("phone"),
                None,
                None
            ),
            Ok(1)
        );
        device.line();
        drop(device);
        assert_eq!(harness.event(), disconnected_event());
        assert_eq!(
            harness.event(),
            Event::DetachSink {
                device_id: "D1".into(),
                reason: "grace_expired".into()
            }
        );
        let mut again = harness.connect();
        again.send(&HELLO.replace("\"protocol\"", "\"resume_after_seq\":1,\"protocol\""));
        again.line();
        assert_eq!(
            again.line(),
            "{\"action\":\"stop\",\"reason\":\"returned_to_mac\",\"seq\":2,\"type\":\"speech_control\"}\n"
        );
        assert_eq!(
            harness.event(),
            Event::AttachSink {
                device_id: "D1".into()
            }
        );
    }

    #[test]
    fn a_phone_back_within_the_grace_period_stays_the_sink() {
        let harness = Harness::with(true, Arc::new(|| 0.0), 0.3);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        drop(device);
        assert_eq!(harness.event(), disconnected_event());
        let mut again = harness.connect();
        again.send(&HELLO.replace("\"protocol\"", "\"resume_after_seq\":0,\"protocol\""));
        again.line();
        assert_eq!(
            harness.event(),
            Event::AttachSink {
                device_id: "D1".into()
            }
        );
        harness.event();
        // Past the first disconnect's grace period: nothing is detached and
        // no stop is sent.
        assert!(
            harness
                .events
                .recv_timeout(Duration::from_millis(600))
                .is_err()
        );
        let session = harness.server.session("D1").unwrap();
        assert_eq!(session.speech_control("stop", "superseded", None), Ok(1));
    }

    #[test]
    fn a_phone_in_remote_mode_is_routable_only_through_the_grace_period() {
        let now = Arc::new(Mutex::new(100.0));
        let clock = Arc::clone(&now);
        // Long enough that the timer stays out of the way of this check.
        let harness = Harness::with(true, Arc::new(move || *lock(&clock)), 30.0);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        let session = harness.server.session("D1").unwrap();
        drop(device);
        assert_eq!(harness.event(), disconnected_event());
        *lock(&now) = 129.0;
        assert!(session.routable());
        *lock(&now) = 131.0;
        assert!(!session.routable());
    }

    #[test]
    fn a_phone_ahead_of_a_restarted_bridge_keeps_its_numbering() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(&HELLO.replace("\"protocol\"", "\"resume_after_seq\":81,\"protocol\""));
        // The welcome still tells the phone the bridge started again...
        assert_eq!(
            device.line(),
            "{\"dropped\":true,\"protocol\":1,\"resumed_from\":81,\"server_seq\":0,\"session_state\":\"running\",\"type\":\"welcome\"}\n"
        );
        // ...but the next reply does not reuse a seq already in its chat.
        let session = harness.server.session("D1").unwrap();
        assert_eq!(
            session.speech(
                "final",
                "orchestrator",
                "one",
                None,
                Some("phone"),
                None,
                None
            ),
            Ok(82)
        );
    }

    #[test]
    fn controls_map_to_fifo_tokens_and_need_a_session() {
        let harness = Harness::new(false);
        let mut device = harness.connect();
        device.send(HELLO);
        assert!(device.line().contains("\"session_state\":\"idle\""));
        device.send(&format!(
            r#"{{"action":"interrupt","client_id":"{CLIENT}","type":"control"}}"#
        ));
        assert_eq!(
            device.line(),
            "{\"code\":\"no_session\",\"message\":\"Relay Runner is not running a session\",\"type\":\"error\"}\n"
        );
        harness.server.set_attached(true);
        device.send(&format!(
            r#"{{"action":"interrupt","client_id":"{CLIENT}","type":"control"}}"#
        ));
        harness.event();
        harness.event();
        assert_eq!(
            harness.event(),
            Event::Item {
                text: "__INTERRUPT__".into(),
                device_id: "D1".into(),
                client_id: CLIENT.into(),
                control: true,
                agent: None
            }
        );
    }

    #[test]
    fn the_status_probe_answers_and_closes() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(r#"{"type":"identify","device_id":"D1","command":"status"}"#);
        assert_eq!(
            device.line(),
            "{\"seq\":0,\"text\":\"running\",\"type\":\"status\"}\n"
        );
        assert_eq!(device.line(), "");
    }

    #[test]
    fn close_detaches_every_device_and_removes_the_socket() {
        let harness = Harness::new(true);
        let mut device = harness.connect();
        device.send(HELLO);
        device.line();
        harness.event();
        harness.event();
        harness.server.close();
        // The device's reader thread reports the dropped connection as
        // "disconnected" at its own pace, before or after close's events.
        let next = || loop {
            match harness.event() {
                Event::Device {
                    state: "disconnected",
                    ..
                } => continue,
                event => break event,
            }
        };
        assert_eq!(
            next(),
            Event::DetachSink {
                device_id: "D1".into(),
                reason: "closed".into()
            }
        );
        assert_eq!(
            next(),
            Event::DetachMirror {
                device_id: "D1".into()
            }
        );
        assert!(!harness.path.exists());
        assert_eq!(device.line(), "");
    }
}
