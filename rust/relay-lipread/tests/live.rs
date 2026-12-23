//! The service against Speechless's own live engine: the same frames and face anchors through
//! both, from `scripts/lipread/reference.py live`. Skipped with a message when the model or the
//! fixtures are not on this Mac, as in CI.
//!
//!     cargo test --release --locked -p relay-lipread --test live -- --nocapture
//!
//! RELAY_LIPREAD_REFERENCE_DIR   the reference cache, by default
//!                               ~/Library/Caches/relay-runner/lipread-reference

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::time::{Duration, Instant};

use relay_lipread::{CROP_SIDE, Capture, Event, Face, Image, at_25_fps, default_model_dir};
use serde_json::Value;

/// The largest difference of one pixel, of 255, and the largest mean difference.
const WORST: u8 = 1;
const MEAN: f64 = 0.001;

fn fixtures() -> Option<(PathBuf, Vec<Value>)> {
    let cache = std::env::var_os("RELAY_LIPREAD_REFERENCE_DIR").map_or_else(
        || {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("Library/Caches/relay-runner/lipread-reference")
        },
        PathBuf::from,
    );
    let index = cache.join("live/index.json");
    let Ok(cases) = std::fs::read(&index) else {
        eprintln!(
            "skipped: {} is missing; see docs/specs/lipread-pipeline.md",
            index.display()
        );
        return None;
    };
    Some((cache.join("live"), serde_json::from_slice(&cases).unwrap()))
}

/// One frame of a case: its time, its pixels and the eleven face values.
struct Frame<'a> {
    micros: u64,
    pixels: &'a [u8],
    face: Option<[f32; 11]>,
}

fn size(case: &Value) -> (usize, usize) {
    let side = |name: &str| case[name].as_u64().unwrap() as usize;
    (side("width"), side("height"))
}

fn frames<'a>(case: &Value, pixels: &'a [u8]) -> Vec<Frame<'a>> {
    let (width, height) = size(case);
    let sent = case["frames"].as_array().unwrap();
    assert_eq!(pixels.len(), sent.len() * width * height);
    let face = |values: &Vec<Value>| std::array::from_fn(|i| values[i].as_f64().unwrap() as f32);
    pixels
        .chunks_exact(width * height)
        .zip(sent)
        .map(|(pixels, frame)| Frame {
            micros: frame["micros"].as_u64().unwrap(),
            pixels,
            face: frame["face"].as_array().map(face),
        })
        .collect()
}

#[test]
fn crops_match_the_python_reference() {
    let Some((folder, cases)) = fixtures() else {
        return;
    };
    let mut failures = vec![];
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let (width, height) = size(&case);
        let pixels = std::fs::read(folder.join(format!("{name}.frames"))).unwrap();
        let expected = std::fs::read(folder.join(format!("{name}.crops"))).unwrap();
        let mut capture = Capture::default();
        let mut events = vec![];
        for frame in frames(&case, &pixels) {
            let image = Image {
                width,
                height,
                pixels: frame.pixels.to_vec(),
            };
            let face = frame.face.map(|v| Face {
                anchors: [[v[0], v[1]], [v[2], v[3]], [v[4], v[5]], [v[6], v[7]]],
                lip_opening: v[8],
                mouth_width: v[9],
                eye_distance: v[10],
            });
            events.extend(capture.frame(frame.micros as f64 * 1e-6, image, face.as_ref()));
        }
        if case["finish_now"] == true {
            events.extend(capture.finish());
        }
        let mut lengths = vec![];
        let mut found: Vec<u8> = vec![];
        for event in &events {
            if let Event::Ended { crops, .. } = event {
                let crops = at_25_fps(crops);
                lengths.push(crops.len() as u64);
                found.extend(crops.iter().flat_map(|c| [&c.lip[..], &c.face]).flatten());
            }
        }
        let phrases = case["phrases"].as_array().unwrap();
        let wanted: Vec<u64> = phrases
            .iter()
            .map(|p| p["crops"].as_u64().unwrap())
            .collect();
        assert_eq!(lengths, wanted, "{name}: crops of each phrase");
        let side = CROP_SIDE * CROP_SIDE;
        for (stream, first) in [("lip", 0), ("face", side)] {
            let part = |all: &[u8]| -> Vec<u8> {
                all.chunks_exact(2 * side)
                    .flat_map(|crops| &crops[first..first + side])
                    .copied()
                    .collect()
            };
            let (found, expected) = (part(&found), part(&expected));
            assert_eq!(found.len(), expected.len());
            let differences = found.iter().zip(&expected).map(|(a, b)| a.abs_diff(*b));
            let worst = differences.clone().max().unwrap();
            let mean = differences.map(f64::from).sum::<f64>() / found.len() as f64;
            println!(
                "{name}: {stream} crops differ by at most {worst} of 255, {mean:.5} on average"
            );
            if worst > WORST || mean > MEAN {
                failures.push(format!("{name}: {stream} crops"));
            }
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}

/// The service, killed when the test ends early.
struct Service(Child);

impl Drop for Service {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn connect(socket: &Path) -> UnixStream {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        match UnixStream::connect(socket) {
            Ok(stream) => return stream,
            Err(error) if Instant::now() > deadline => panic!("{}: {error}", socket.display()),
            Err(_) => std::thread::sleep(Duration::from_millis(20)),
        }
    }
}

fn send(stream: &mut UnixStream, kind: u8, payload: &[u8]) {
    let mut message = (payload.len() as u32).to_le_bytes().to_vec();
    message.push(kind);
    message.extend(payload);
    stream.write_all(&message).unwrap();
}

#[test]
fn the_service_reads_what_the_python_reference_reads() {
    let Some((folder, cases)) = fixtures() else {
        return;
    };
    let model = default_model_dir().join("encoder.safetensors");
    if !model.exists() {
        eprintln!("skipped: {} is missing", model.display());
        return;
    }
    // Not in TMPDIR, which is too long for a socket path.
    let socket = PathBuf::from(format!(
        "/tmp/relay-lipread-test-{}.sock",
        std::process::id()
    ));
    let mut service = Service(
        Command::new(env!("CARGO_BIN_EXE_relay-lipread"))
            .args(["serve", "--socket"])
            .arg(&socket)
            .spawn()
            .unwrap(),
    );
    let mut stream = connect(&socket);
    let mut events = BufReader::new(stream.try_clone().unwrap())
        .lines()
        .map(|line| serde_json::from_str::<Value>(&line.unwrap()).unwrap());
    let mut failures = vec![];
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let (width, height) = size(&case);
        let pixels = std::fs::read(folder.join(format!("{name}.frames"))).unwrap();
        for frame in frames(&case, &pixels) {
            let mut payload = frame.micros.to_le_bytes().to_vec();
            for word in [width as u32, height as u32, u32::from(frame.face.is_some())] {
                payload.extend(word.to_le_bytes());
            }
            for value in frame.face.unwrap_or_default() {
                payload.extend(value.to_le_bytes());
            }
            payload.extend(frame.pixels);
            send(&mut stream, 1, &payload);
        }
        send(&mut stream, 0, br#"{"op": "finish_now"}"#);
        let mut finals = vec![];
        loop {
            let event = events.next().expect("the service goes on");
            match event["event"].as_str().unwrap() {
                "final" => finals.push(event["text"].as_str().unwrap().to_owned()),
                "boundary" => break,
                "error" => panic!("{event}"),
                _ => {}
            }
        }
        // The next case starts at an earlier time.
        send(&mut stream, 0, br#"{"op": "reset"}"#);
        println!("{name}: {finals:?}");
        let phrases = case["phrases"].as_array().unwrap();
        let expected: Vec<&str> = phrases
            .iter()
            .map(|p| p["text"].as_str().unwrap())
            .collect();
        if finals != expected {
            failures.push(format!("{name}: {finals:?} is not {expected:?}"));
        }
    }
    send(&mut stream, 0, br#"{"op": "shutdown"}"#);
    assert!(service.0.wait().unwrap().success());
    assert!(failures.is_empty(), "{failures:#?}");
}
