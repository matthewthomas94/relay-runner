//! One client on a Unix socket: its binary messages in, JSON events out, and when to stop. Shared
//! by the lip-reading service and by the recorder for lip calibration. The messages are
//! described in docs/specs/lipread-service-protocol.md.

use std::io::{ErrorKind, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, Sender};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::align::Image;
use crate::capture::Face;

pub const PROTOCOL: u32 = 1;
/// The type byte of a message from the client.
pub const REQUEST: u8 = 0;
pub const FRAME: u8 = 1;
/// The numbers before a frame's pixels.
const FRAME_HEADER: usize = 64;
const MAX_MESSAGE: usize = 16 << 20;
/// Anchors farther out than this are no part of any frame.
const MAX_POSITION: f32 = 100_000.0;

static STOP: AtomicBool = AtomicBool::new(false);

extern "C" fn request_stop(_signal: libc::c_int) {
    STOP.store(true, Ordering::SeqCst);
}

/// Has the signals that ask a process to end noted for `stopped`, and returns its parent.
pub fn watch_signals() -> i32 {
    for signal in [libc::SIGTERM, libc::SIGINT] {
        // SAFETY: the handler only stores to an atomic.
        unsafe { libc::signal(signal, request_stop as *const () as libc::sighandler_t) };
    }
    // SAFETY: getppid has no preconditions.
    unsafe { libc::getppid() }
}

/// Ends the process without running the exit handlers of MLX and Metal, which must not run while
/// another thread is in them.
pub fn exit(status: i32) -> ! {
    // SAFETY: _exit has no preconditions.
    unsafe { libc::_exit(status) }
}

/// Runs a service for one client and ends the process.
pub fn serve_one(socket: &Path, serve: impl FnOnce(i32) -> std::io::Result<i32>) -> ! {
    let status = serve(watch_signals()).unwrap_or_else(|error| {
        eprintln!("relay-lipread: {}: {error}", socket.display());
        1
    });
    exit(status)
}

/// Whether models are replaced by their stand-ins.
pub fn is_test_mode() -> bool {
    environment("RELAY_LIPREAD_TEST_MODE").as_deref() == Some("1")
}

pub fn environment(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|value| !value.is_empty())
}

pub fn milliseconds(name: &str) -> Duration {
    Duration::from_millis(
        environment(name)
            .and_then(|value| value.parse().ok())
            .unwrap_or(0),
    )
}

pub fn micros(seconds: f64) -> u64 {
    (seconds * 1e6).round() as u64
}

/// How the connection ended.
#[derive(Debug, PartialEq)]
pub enum End {
    /// By `shutdown`, or the client closed it.
    Normal,
    /// The bytes no longer make sense.
    Broken,
}

/// The next message from the client, or what ended the connection.
pub enum Message {
    /// Its type byte. The payload is in the buffer.
    Read(u8),
    Closed,
    /// It cannot be right, and the message after it cannot be found.
    TooLarge(String),
}

pub fn read_message(connection: &mut impl Read, payload: &mut Vec<u8>) -> Message {
    let mut head = [0; 5];
    if connection.read_exact(&mut head).is_err() {
        return Message::Closed;
    }
    let length = u32::from_le_bytes([head[0], head[1], head[2], head[3]]) as usize;
    if length > MAX_MESSAGE {
        // More likely lost framing than a message of that size.
        return Message::TooLarge(format!(
            "A message of {length} bytes is over the limit of {MAX_MESSAGE}."
        ));
    }
    payload.resize(length, 0);
    if connection.read_exact(payload).is_err() {
        return Message::Closed;
    }
    Message::Read(head[4])
}

/// A frame message: its time in seconds, its image and the face in it.
pub fn frame(message: &[u8]) -> std::result::Result<(f64, Image, Option<Face>), &'static str> {
    let Some((header, pixels)) = message.split_at_checked(FRAME_HEADER) else {
        return Err("The frame is shorter than its header.");
    };
    let word = |at: usize| u32::from_le_bytes(header[at..at + 4].try_into().expect("4 bytes"));
    let micros = u64::from_le_bytes(header[..8].try_into().expect("8 bytes"));
    let (width, height) = (word(8) as usize, word(12) as usize);
    if width == 0 || height == 0 || width.checked_mul(height) != Some(pixels.len()) {
        return Err("The frame's pixels do not match its width and height.");
    }
    let face = if word(16) & 1 == 1 {
        let values: [f32; 11] = std::array::from_fn(|i| f32::from_bits(word(20 + 4 * i)));
        // Also false for a NaN.
        if !values.iter().all(|value| value.abs() <= MAX_POSITION) {
            return Err("A face value is not a number or far outside the frame.");
        }
        Some(Face {
            anchors: std::array::from_fn(|i| [values[2 * i], values[2 * i + 1]]),
            lip_opening: values[8],
            mouth_width: values[9],
            eye_distance: values[10],
        })
    } else {
        None
    };
    let image = Image {
        width,
        height,
        pixels: pixels.to_vec(),
    };
    Ok((micros as f64 * 1e-6, image, face))
}

pub fn write_events(mut connection: UnixStream, events: &Receiver<Option<Value>>) {
    while let Ok(Some(event)) = events.recv() {
        if connection
            .write_all(format!("{event}\n").as_bytes())
            .is_err()
        {
            // The reading side sees the end of the connection too.
            return;
        }
    }
}

/// Has what was said last still reach a client that reads.
pub fn finish_writing(out: &Sender<Option<Value>>, writer: &JoinHandle<()>) {
    let _ = out.send(None);
    let deadline = Instant::now() + Duration::from_secs(1);
    while !writer.is_finished() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(5));
    }
}

/// The socket, open to its owner only. A leftover file at the path is replaced.
pub fn listen(path: &Path) -> std::io::Result<UnixListener> {
    let _ = std::fs::remove_file(path);
    // SAFETY: umask has no preconditions; the previous mask is restored. No other thread runs yet.
    let previous = unsafe { libc::umask(0o177) };
    let listener = UnixListener::bind(path);
    // SAFETY: as above.
    unsafe { libc::umask(previous) };
    listener
}

/// Whether the process should end: a signal came, or its parent has gone.
pub fn stopped(parent: i32) -> bool {
    // SAFETY: getppid has no preconditions.
    STOP.load(Ordering::SeqCst) || unsafe { libc::getppid() } != parent
}

/// The one connection, or `None` when the process should end first. One client for the life of
/// the process: afterwards the path is free again.
pub fn accept(
    listener: UnixListener,
    socket: &Path,
    parent: i32,
) -> std::io::Result<Option<UnixStream>> {
    let connection = wait_for_client(&listener, parent);
    drop(listener);
    let _ = std::fs::remove_file(socket);
    connection
}

fn wait_for_client(listener: &UnixListener, parent: i32) -> std::io::Result<Option<UnixStream>> {
    listener.set_nonblocking(true)?;
    while !stopped(parent) {
        match listener.accept() {
            Ok((connection, _)) => {
                connection.set_nonblocking(false)?;
                return Ok(Some(connection));
            }
            Err(error) if error.kind() == ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(20));
            }
            Err(error) if error.kind() == ErrorKind::Interrupted => {}
            Err(error) => return Err(error),
        }
    }
    Ok(None)
}

pub fn spawn<T: Send + 'static>(
    name: &str,
    body: impl FnOnce() -> T + Send + 'static,
) -> std::io::Result<JoinHandle<T>> {
    std::thread::Builder::new()
        .name(name.to_owned())
        .spawn(body)
}
