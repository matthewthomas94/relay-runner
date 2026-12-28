//! Recording sentences for lip calibration: the same camera frames the lip-reading service takes,
//! and which sentence the user is asked to mouth. It finds where the mouthing starts and ends by
//! itself, says whether each take is of use, and keeps those that are. It needs no model. The
//! protocol is docs/specs/lipread-calibration.md.

use std::io::{BufReader, Read};
use std::path::Path;
use std::sync::mpsc::{Sender, channel};
use std::time::Duration;

use serde_json::{Value, json};

use crate::align::{Anchors, Image};
use crate::calibration::{Store, Take};
use crate::capture::{Capture, Event, Face, TimedCrop, at_25_fps};
use crate::text;
use crate::wire::{
    End, FRAME, Message, PROTOCOL, REQUEST, accept, finish_writing, frame, listen, read_message,
    serve_one, spawn, stopped, write_events,
};

/// Without a face for this long there is nobody to record.
const NO_FACE_SECONDS: f64 = 3.0;
/// With a face, and still nothing that looks like mouthing.
const NO_MOUTHING_SECONDS: f64 = 10.0;
/// A longer gap between two crops loses part of a word.
const LONGEST_GAP: f64 = 0.25;
/// No one mouths a word faster than this on average.
const SHORTEST_WORD: f64 = 0.15;
/// Longer than any calibration sentence takes; probably talking to someone else.
const LONGEST_TAKE: f64 = 12.0;
/// What `Capture` keeps before the first movement and after the last.
const LEAD: f64 = 0.48;
const TAIL: f64 = 0.33;
/// Mean luma, of 255, below which a face, or a frame without one, is too dark. The model makes
/// a tenth to a quarter more errors at 30 (spikes/lipread-runtime/CALIBRATION.md).
const DARK_FACE: f64 = 30.0;
const DARK_FRAME: f64 = 20.0;
/// How far the base of the nose is in front of the eyes, relative to the distance between them.
/// With it `turn` is within 3 degrees of Apple Vision's yaw on average, over the clips in
/// spikes/lipread-runtime/ANCHORS.md.
const NOSE_DEPTH: f64 = 0.45;

/// Why a take is of no use.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Reason {
    NoFace,
    FaceLost,
    HardlyMoved,
    TooShort,
    TooLong,
    TooDark,
}

impl Reason {
    fn name(self) -> &'static str {
        match self {
            Self::NoFace => "no_face",
            Self::FaceLost => "face_lost",
            Self::HardlyMoved => "hardly_moved",
            Self::TooShort => "too_short",
            Self::TooLong => "too_long",
            Self::TooDark => "too_dark",
        }
    }
}

/// The sentence that is being recorded.
struct Wanted {
    id: u64,
    text: String,
    test: bool,
    /// The time of the first frame after it was asked for, or after the last reason was given.
    since: Option<f64>,
}

/// What a frame led to.
#[derive(Debug, PartialEq)]
enum Outcome {
    Usable(Take),
    Unusable(Reason),
}

/// Watches one face for the sentence that is wanted.
#[derive(Default)]
struct Recorder {
    capture: Capture,
    wanted: Option<Wanted>,
    /// The time of the last frame with a face.
    seen: Option<f64>,
}

impl Recorder {
    fn ask(&mut self, wanted: Wanted) {
        self.wanted = Some(wanted);
        self.capture.clear();
        self.seen = None;
    }

    /// Takes the next frame. The first value is a `face` event, if one is due.
    fn frame(
        &mut self,
        now: f64,
        image: Image,
        face: Option<Face>,
    ) -> (Option<Value>, Option<Outcome>) {
        let dark = face.is_none() && brightness(&image.pixels) < DARK_FRAME;
        let size = [image.width as f64, image.height as f64];
        let before = self.seen;
        if face.is_some() {
            self.seen = Some(now);
        }
        let (mut event, mut outcome) = (None, None);
        for led_to in self.capture.frame(now, image, face.as_ref()) {
            match led_to {
                Event::Face { id, motion, .. } => {
                    let wanted = self.wanted.as_ref().map_or(0, |wanted| wanted.id);
                    let active = id.is_some() && self.wanted.is_some();
                    event = Some(face_event(wanted, active, motion, face.as_ref(), size));
                }
                Event::Ended {
                    crops, readable, ..
                } => outcome = self.judge(&crops, readable, before.unwrap_or(now)),
                Event::Started { .. } | Event::Preview { .. } => {}
            }
        }
        if outcome.is_none() && self.capture.current().is_none() {
            outcome = self.waited(now, dark);
        }
        match &outcome {
            Some(Outcome::Usable(_)) => self.wanted = None,
            Some(Outcome::Unusable(_)) => {
                if let Some(wanted) = &mut self.wanted {
                    wanted.since = Some(now);
                }
            }
            None => {}
        }
        (event, outcome)
    }

    /// Whether the wait for the mouthing to begin has become too long.
    fn waited(&mut self, now: f64, dark: bool) -> Option<Outcome> {
        let wanted = self.wanted.as_mut()?;
        let since = *wanted.since.get_or_insert(now);
        // The clock went back, as after another camera was chosen.
        if now < since {
            wanted.since = Some(now);
            return None;
        }
        let gone = now - self.seen.map_or(since, |seen| seen.max(since));
        let reason = if gone > NO_FACE_SECONDS {
            if dark {
                Reason::TooDark
            } else {
                Reason::NoFace
            }
        } else if now - since > NO_MOUTHING_SECONDS && self.seen == Some(now) {
            Reason::HardlyMoved
        } else {
            return None;
        };
        Some(Outcome::Unusable(reason))
    }

    /// Judges a finished movement of the mouth. `seen` is when the face was last there before
    /// this frame.
    fn judge(&self, crops: &[TimedCrop], readable: bool, seen: f64) -> Option<Outcome> {
        let wanted = self.wanted.as_ref()?;
        let (first, last) = (crops.first()?.0, crops.last()?.0);
        let gap = crops
            .windows(2)
            .any(|pair| pair[1].0 - pair[0].0 > LONGEST_GAP);
        // The frames after a sentence are cut off, so when none were, it was not over.
        let complete = last < seen;
        let pixels: Vec<f64> = crops.iter().map(|crop| brightness(&crop.1.face)).collect();
        let mouthing = last - first - LEAD - TAIL;
        let words = text::word_count(&wanted.text) as f64;
        let reason = if pixels.iter().sum::<f64>() / (pixels.len() as f64) < DARK_FACE {
            Reason::TooDark
        } else if last - first > LONGEST_TAKE {
            Reason::TooLong
        } else if gap || !complete {
            Reason::FaceLost
        } else if !readable {
            Reason::HardlyMoved
        } else if mouthing < words * SHORTEST_WORD {
            Reason::TooShort
        } else {
            return Some(Outcome::Usable(Take {
                text: wanted.text.clone(),
                test: wanted.test,
                crops: at_25_fps(crops),
            }));
        };
        Some(Outcome::Unusable(reason))
    }
}

fn brightness(pixels: &[u8]) -> f64 {
    let sum: u64 = pixels.iter().map(|&pixel| u64::from(pixel)).sum();
    sum as f64 / pixels.len().max(1) as f64
}

/// `size` is the frame's width and height.
fn face_event(id: u64, active: bool, motion: f64, face: Option<&Face>, size: [f64; 2]) -> Value {
    let mut event = json!({
        "event": "face", "id": id, "found": face.is_some(), "active": active, "motion": motion,
    });
    if let Some(face) = face {
        let head = Head::of(&face.anchors, size);
        for (name, value) in [
            ("x", head.x),
            ("y", head.y),
            ("size", head.size),
            ("turn", head.turn),
            ("tilt", head.tilt),
        ] {
            event[name] = json!(value);
        }
    }
    event
}

/// Where the head is and how it is held, as seen in the unmirrored frame.
#[derive(Debug)]
struct Head {
    /// The middle of the face, from 0 at the left and the top to 1.
    x: f64,
    y: f64,
    /// The distance between the eyes, relative to the width of the frame.
    size: f64,
    /// Degrees: positive with the nose towards the right of the frame.
    turn: f64,
    /// Degrees: positive when turned clockwise.
    tilt: f64,
}

impl Head {
    fn of(anchors: &Anchors, [width, height]: [f64; 2]) -> Self {
        let [right_eye, left_eye, nose, _] = anchors.map(|point| point.map(f64::from));
        let mean = |axis: usize| anchors.iter().map(|p| f64::from(p[axis])).sum::<f64>() / 4.0;
        let across = [left_eye[0] - right_eye[0], left_eye[1] - right_eye[1]];
        // Eyes on one spot would divide by nothing.
        let apart = across[0].hypot(across[1]).max(1e-6);
        let aside = |axis: usize| {
            let middle = (left_eye[axis] + right_eye[axis]) / 2.0;
            (nose[axis] - middle) * across[axis]
        };
        // How far the nose is to the side of the middle between the eyes.
        let offset = (aside(0) + aside(1)) / (apart * apart);
        Self {
            x: mean(0) / width,
            y: mean(1) / height,
            size: apart / width,
            turn: (offset / NOSE_DEPTH).atan().to_degrees(),
            tilt: across[1].atan2(across[0]).to_degrees(),
        }
    }
}

/// The sentence of a request, or `None` when it is not a usable one.
fn sentence(request: &Value) -> Option<Wanted> {
    let text = text::plain(request["text"].as_str()?);
    text::tokens(&text)?;
    Some(Wanted {
        id: request["id"].as_u64()?,
        text,
        test: request["test"].as_bool()?,
        since: None,
    })
}

/// Reads the client's messages until the connection ends.
fn intake(mut connection: impl Read, store: &Store, out: &Sender<Option<Value>>) -> End {
    // Without a writer the connection is gone, and so soon is the process.
    let emit = |event: Value| drop(out.send(Some(event)));
    let error = |id: u64, code: &str, message: &str| {
        emit(json!({"event": "error", "id": id, "code": code, "message": message}));
    };
    let mut recorder = Recorder::default();
    // The takes kept since the client connected, newest last.
    let mut kept: Vec<u64> = vec![];
    let mut message = vec![];
    loop {
        let read = read_message(&mut connection, &mut message);
        let id = recorder.wanted.as_ref().map_or(0, |wanted| wanted.id);
        let kind = match read {
            Message::Read(kind) => kind,
            Message::Closed => return End::Normal,
            Message::TooLarge(text) => {
                error(id, "message_too_large", &text);
                return End::Broken;
            }
        };
        match kind {
            FRAME => {
                let (now, image, face) = match frame(&message) {
                    Ok(frame) => frame,
                    Err(problem) => {
                        error(id, "invalid_frame", problem);
                        continue;
                    }
                };
                let (event, outcome) = recorder.frame(now, image, face);
                event.map(emit);
                match outcome {
                    None => {}
                    Some(Outcome::Unusable(reason)) => emit(json!({
                        "event": "take", "id": id, "usable": false, "reason": reason.name(),
                    })),
                    Some(Outcome::Usable(take)) => match store.save(&take) {
                        Ok(number) => {
                            kept.push(number);
                            emit(json!({
                                "event": "take",
                                "id": id,
                                "usable": true,
                                "take": number,
                                "frames": take.crops.len(),
                            }));
                        }
                        Err(problem) => {
                            eprintln!("relay-lipread: keeping a take failed: {problem}");
                            error(id, "save_failed", "The take could not be kept.");
                        }
                    },
                }
            }
            REQUEST => {
                let request: Value = serde_json::from_slice(&message).unwrap_or_default();
                match request["op"].as_str() {
                    Some("sentence") => match sentence(&request) {
                        Some(wanted) => recorder.ask(wanted),
                        None => {
                            let text = "A sentence needs a whole number as id, a text of words \
                                        the model knows, and whether it is for the test.";
                            error(id, "invalid_request", text);
                        }
                    },
                    Some("discard") => {
                        let newest = kept.pop();
                        match newest.map(|number| store.remove(number)) {
                            Some(Err(problem)) => {
                                eprintln!("relay-lipread: discarding a take failed: {problem}");
                                error(id, "discard_failed", "The take could not be deleted.");
                            }
                            _ => emit(json!({
                                "event": "discarded", "id": id, "take": newest.unwrap_or(0),
                            })),
                        }
                    }
                    Some("shutdown") => return End::Normal,
                    Some(_) => error(id, "unknown_op", "Unknown op."),
                    None => {
                        let text = "A request must be a JSON object with an op.";
                        error(id, "invalid_request", text);
                    }
                }
            }
            _ => error(id, "unknown_message", "Unknown message type."),
        }
    }
}

/// Records for one client and ends the process.
pub fn record(socket: &Path, store: Store) -> ! {
    serve_one(socket, |parent| record_client(socket, store, parent))
}

fn record_client(socket: &Path, store: Store, parent: i32) -> std::io::Result<i32> {
    let listener = listen(socket)?;
    let Some(connection) = accept(listener, socket, parent)? else {
        return Ok(0);
    };
    let (out, events) = channel();
    let takes = store.entries().map_err(std::io::Error::other)?;
    let takes = takes
        .iter()
        .map(|take| json!({"take": take.number, "text": take.text, "test": take.test}));
    let _ = out.send(Some(json!({
        "event": "ready",
        "id": 0,
        "protocol": PROTOCOL,
        "pid": std::process::id(),
        "takes": takes.collect::<Vec<_>>(),
    })));
    let writer = {
        let connection = connection.try_clone()?;
        spawn("write", move || write_events(connection, &events))?
    };
    let intake = {
        let out = out.clone();
        let connection = BufReader::with_capacity(1 << 16, connection);
        spawn("frames", move || intake(connection, &store, &out))?
    };
    let status = loop {
        if stopped(parent) {
            break 0;
        }
        if intake.is_finished() {
            break i32::from(!matches!(intake.join(), Ok(End::Normal)));
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    finish_writing(&out, &writer);
    Ok(status)
}

#[cfg(test)]
mod tests {
    use super::*;

    const FPS: f64 = 30.0;
    const STILL: f32 = 4.0;
    const TEXT: &str = "open the file for me";

    /// Feeds a recorder synthetic frames and keeps when it said what.
    struct Camera {
        recorder: Recorder,
        frames: u32,
        luma: u8,
        said: Vec<(f64, Outcome)>,
    }

    impl Camera {
        fn new() -> Self {
            let mut recorder = Recorder::default();
            recorder.ask(Wanted {
                id: 1,
                text: TEXT.to_owned(),
                test: true,
                since: None,
            });
            Self {
                recorder,
                frames: 0,
                luma: 200,
                said: vec![],
            }
        }

        fn frames(&mut self, seconds: f64, opening: impl Fn(u32) -> Option<f32>) {
            for i in 0..(seconds * FPS).round() as u32 {
                self.frames += 1;
                let now = f64::from(self.frames) / FPS;
                let image = Image {
                    width: 32,
                    height: 32,
                    pixels: vec![self.luma; 32 * 32],
                };
                let face = opening(i).map(|lip_opening| Face {
                    anchors: [[10.0, 10.0], [20.0, 10.0], [15.0, 17.0], [15.0, 21.0]],
                    lip_opening,
                    mouth_width: 50.0,
                    eye_distance: 100.0,
                });
                if let Some(outcome) = self.recorder.frame(now, image, face).1 {
                    self.said.push((now, outcome));
                }
            }
        }

        fn still(&mut self, seconds: f64) {
            self.frames(seconds, |_| Some(STILL));
        }

        fn mouth(&mut self, seconds: f64) {
            self.frames(seconds, |i| Some(if i % 4 < 2 { 12.0 } else { STILL }));
        }

        fn away(&mut self, seconds: f64) {
            self.frames(seconds, |_| None);
        }

        /// The one reason that was given, and when.
        fn reason(&self) -> (f64, Reason) {
            match self.said[..] {
                [(at, Outcome::Unusable(reason))] => (at, reason),
                _ => panic!("{} answers", self.said.len()),
            }
        }
    }

    #[test]
    fn a_mouthed_sentence_is_kept_once_the_mouth_rests() {
        let mut camera = Camera::new();
        camera.still(2.0);
        camera.mouth(2.0);
        camera.still(1.5);
        let [(at, Outcome::Usable(take))] = &camera.said[..] else {
            panic!("{} answers", camera.said.len());
        };
        // Nothing to press: a second without movement is the end.
        assert!((5.0..5.3).contains(at), "{at}");
        assert_eq!((&take.text[..], take.test), (TEXT, true));
        // 2 s, what came just before, and a little after.
        assert!((68..76).contains(&take.crops.len()), "{}", take.crops.len());
        // Mouthing on is no second take of the same sentence.
        camera.mouth(2.0);
        camera.still(20.0);
        assert_eq!(camera.said.len(), 1);
    }

    #[test]
    fn nobody_in_front_of_the_camera_is_no_face() {
        let mut camera = Camera::new();
        camera.away(3.5);
        let (at, reason) = camera.reason();
        assert_eq!(reason, Reason::NoFace);
        assert!((3.0..3.2).contains(&at), "{at}");
    }

    #[test]
    fn a_face_that_goes_while_mouthing_is_lost() {
        let mut camera = Camera::new();
        camera.still(1.0);
        camera.mouth(2.0);
        camera.away(1.0);
        assert_eq!(camera.reason().1, Reason::FaceLost);
        // Also for a moment, which loses part of a word.
        let mut camera = Camera::new();
        camera.still(1.0);
        camera.mouth(1.0);
        camera.away(0.3);
        camera.mouth(1.0);
        camera.still(1.5);
        assert_eq!(camera.reason().1, Reason::FaceLost);
        // Not once the sentence is over.
        let mut camera = Camera::new();
        camera.still(1.0);
        camera.mouth(2.0);
        camera.still(0.6);
        camera.away(1.0);
        assert!(matches!(camera.said[..], [(_, Outcome::Usable(_))]));
    }

    #[test]
    fn a_mouth_that_hardly_moves_is_told_so() {
        let mut camera = Camera::new();
        camera.still(1.0);
        // One small step.
        camera.frames(3.0, |_| Some(STILL + 3.5));
        assert_eq!(camera.reason().1, Reason::HardlyMoved);
        // Movement too small to begin a phrase.
        let mut camera = Camera::new();
        camera.frames(10.5, |i| Some(if i % 4 < 2 { STILL + 2.0 } else { STILL }));
        let (at, reason) = camera.reason();
        assert_eq!(reason, Reason::HardlyMoved);
        assert!((10.0..10.2).contains(&at), "{at}");
    }

    #[test]
    fn part_of_a_sentence_is_too_short() {
        let mut camera = Camera::new();
        camera.still(1.0);
        // Five words need 0.75 s.
        camera.mouth(0.4);
        camera.still(1.5);
        assert_eq!(camera.reason().1, Reason::TooShort);
    }

    #[test]
    fn a_conversation_is_too_long() {
        let mut camera = Camera::new();
        camera.still(1.0);
        camera.mouth(12.0);
        camera.still(1.5);
        assert_eq!(camera.reason().1, Reason::TooLong);
    }

    #[test]
    fn too_little_light_is_named_with_and_without_a_face() {
        let mut camera = Camera::new();
        camera.luma = 20;
        camera.still(1.0);
        camera.mouth(2.0);
        camera.still(1.5);
        assert_eq!(camera.reason().1, Reason::TooDark);
        let mut camera = Camera::new();
        camera.luma = 5;
        camera.away(3.5);
        assert_eq!(camera.reason().1, Reason::TooDark);
    }

    #[test]
    fn after_a_useless_take_the_same_sentence_is_still_wanted() {
        let mut camera = Camera::new();
        camera.still(1.0);
        camera.mouth(0.4);
        camera.still(1.5);
        camera.mouth(2.0);
        camera.still(1.5);
        assert!(matches!(
            camera.said[..],
            [
                (_, Outcome::Unusable(Reason::TooShort)),
                (_, Outcome::Usable(_))
            ]
        ));
    }

    #[test]
    fn the_head_is_described_as_seen_in_the_frame() {
        let level = [[40.0, 50.0], [60.0, 50.0], [50.0, 60.0], [50.0, 72.0]];
        let head = Head::of(&level, [200.0, 100.0]);
        assert_eq!((head.x, head.y, head.size), (0.25, 0.58, 0.1));
        assert_eq!((head.turn, head.tilt), (0.0, 0.0));
        // The nose 9 px to the right of the middle, of 20 between the eyes.
        let turned = [[40.0, 50.0], [60.0, 50.0], [59.0, 60.0], [55.0, 72.0]];
        assert!((Head::of(&turned, [200.0, 100.0]).turn - 45.0).abs() < 1e-4);
        // The same face, the image's right eye 20 px lower: clockwise, and still not turned.
        let tilted = [[40.0, 40.0], [60.0, 60.0], [40.0, 60.0], [30.0, 70.0]];
        let head = Head::of(&tilted, [200.0, 100.0]);
        assert!(
            (head.tilt - 45.0).abs() < 1e-4 && head.turn.abs() < 1e-4,
            "{head:?}"
        );
        // Anchors on one spot give numbers all the same.
        let spot = Head::of(&[[5.0, 5.0]; 4], [10.0, 10.0]);
        assert!(spot.turn.is_finite() && spot.tilt.is_finite());
    }
}
