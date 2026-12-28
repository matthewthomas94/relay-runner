//! Finding phrases in the frames of a camera and collecting their crops, ported from
//! `Capture` and `frames25` in Speechless `Engine/live.py` (MIT).

use std::collections::VecDeque;
use std::sync::Arc;

use crate::align::{Anchors, CROP_SIDE, Crop, Image, crop, smooth};
use crate::{CROP, Clip};

/// Frames whose anchors are averaged for one crop, at most.
const WINDOW: usize = 13;
/// Mouth movement above this starts a phrase when `START_FRAMES` in a row have it.
const START_MOTION: f64 = 0.032;
const START_FRAMES: u32 = 2;
/// Movement above this keeps a phrase going.
const KEEP_MOTION: f64 = 0.024;
/// The model reads 25 frames a second, and at most this many.
const FRAME_SECONDS: f64 = 0.04;
const MOST_FRAMES: usize = 490;

/// What the app found in a frame, in pixels of that frame. See docs/specs/lipread-pipeline.md.
#[derive(Clone, Copy, Debug)]
pub struct Face {
    pub anchors: Anchors,
    pub lip_opening: f32,
    pub mouth_width: f32,
    pub eye_distance: f32,
}

/// The crops of one frame and its capture time in seconds.
pub type TimedCrop = (f64, Arc<Crop>);

/// What a frame, or the end of a phrase, led to.
#[derive(Debug)]
pub enum Event {
    Started {
        id: u64,
    },
    /// The phrase so far is worth reading.
    Preview {
        id: u64,
        crops: Vec<TimedCrop>,
    },
    /// `readable` is false when the mouth moved too little or too briefly to have said anything.
    Ended {
        id: u64,
        crops: Vec<TimedCrop>,
        readable: bool,
    },
    /// Shows that the camera and the face tracker work, at most 30 times a second. `id` is the
    /// phrase in progress and `start` the time of its first frame.
    Face {
        id: Option<u64>,
        start: Option<f64>,
        found: bool,
        motion: f64,
    },
}

/// A frame that later frames may still improve.
struct Recent {
    seconds: f64,
    image: Image,
    anchors: Anchors,
}

struct Phrase {
    crops: Vec<TimedCrop>,
    started: f64,
    last_motion: f64,
    last_preview: f64,
}

impl Phrase {
    /// The mouth has not moved for long enough to have said something.
    fn is_weak(&self) -> bool {
        self.last_motion - self.started < 0.18
    }

    fn seconds(&self) -> f64 {
        match (self.crops.first(), self.crops.last()) {
            (Some(first), Some(last)) => last.0 - first.0,
            _ => 0.0,
        }
    }

    fn end(self, id: u64, weak: bool) -> Event {
        let readable = !weak && self.crops.len() >= 5 && self.seconds() >= 0.28;
        Event::Ended {
            id,
            crops: self.crops,
            readable,
        }
    }
}

/// Watches one face. Phrases are numbered from 1 for as long as it lives.
#[derive(Default)]
pub struct Capture {
    last_id: u64,
    phrase: Option<Phrase>,
    /// The newest frames, for smoothing.
    recent: VecDeque<Recent>,
    /// The crops before a phrase starts.
    before: VecDeque<TimedCrop>,
    /// Time, lip opening and mouth width, relative to the eye distance.
    samples: VecDeque<(f64, f64, f64)>,
    /// Frames in a row that moved enough to start a phrase.
    moving: u32,
    last_frame: Option<f64>,
    last_seen: Option<f64>,
    next_face_event: f64,
}

impl Capture {
    /// The phrase in progress.
    pub fn current(&self) -> Option<u64> {
        self.phrase.is_some().then_some(self.last_id)
    }

    /// The newest phrase, ended or not; 0 before the first.
    pub fn last_id(&self) -> u64 {
        self.last_id
    }

    /// Takes the next frame. One that is not later than the frame before is ignored.
    pub fn frame(&mut self, now: f64, image: Image, face: Option<&Face>) -> Vec<Event> {
        let mut events = vec![];
        match self.last_frame {
            Some(last) if now <= last => return events,
            Some(last) if now - last > 0.70 => {
                if self.phrase.is_some() {
                    events = self.finish();
                } else {
                    self.clear();
                }
            }
            _ => {}
        }
        self.last_frame = Some(now);
        let mut motion = 0.0;
        if let Some(face) = face {
            if self.last_seen.is_none_or(|seen| now - seen > 0.35) {
                self.samples.clear();
                self.recent.clear();
            }
            self.last_seen = Some(now);
            motion = self.motion(now, face);
            let crop = Arc::new(crop(&image, &face.anchors));
            self.remember(now, image, face.anchors, crop);
            if let Some(phrase) = &mut self.phrase {
                if motion > KEEP_MOTION {
                    phrase.last_motion = now;
                }
            } else {
                self.moving = if motion > START_MOTION {
                    self.moving + 1
                } else {
                    0
                };
                if self.moving >= START_FRAMES {
                    self.last_id += 1;
                    self.phrase = Some(Phrase {
                        crops: std::mem::take(&mut self.before).into(),
                        started: now,
                        last_motion: now,
                        last_preview: now,
                    });
                    events.push(Event::Started { id: self.last_id });
                }
            }
        } else {
            self.moving = 0;
        }
        self.check_phrase(now, &mut events);
        if now >= self.next_face_event {
            events.push(Event::Face {
                id: self.current(),
                start: self.phrase.as_ref().map(|phrase| phrase.crops[0].0),
                found: face.is_some(),
                motion,
            });
            // On average 30 a second however unevenly the frames arrive.
            self.next_face_event = (self.next_face_event + 1.0 / 30.0).max(now + 0.012);
        }
        events
    }

    /// Ends the phrase in progress, if any, with every frame taken so far. The next frame starts
    /// afresh.
    pub fn finish(&mut self) -> Vec<Event> {
        self.smooth_tail();
        let ended = self.phrase.take().map(|phrase| {
            let weak = phrase.is_weak();
            phrase.end(self.last_id, weak)
        });
        self.clear();
        let idle = Event::Face {
            id: None,
            start: None,
            found: false,
            motion: 0.0,
        };
        ended.into_iter().chain([idle]).collect()
    }

    /// Ends the phrase in progress at `at`, some time ago. The frames since then go on as the next
    /// phrase, without waiting for new movement. Nothing happens when `at` is not inside the phrase.
    pub fn split(&mut self, at: f64) -> Vec<Event> {
        let Some(phrase) = &mut self.phrase else {
            return vec![];
        };
        let kept = phrase.crops.partition_point(|crop| crop.0 < at);
        if kept == 0 || kept == phrase.crops.len() {
            return vec![];
        }
        let crops = phrase.crops.split_off(kept);
        let next = Phrase {
            started: crops[0].0,
            last_motion: phrase.last_motion.max(crops[0].0),
            last_preview: crops[0].0,
            crops,
        };
        let mut ended = std::mem::replace(phrase, next);
        ended.last_motion = ended.last_motion.min(at);
        let (id, weak) = (self.last_id, ended.is_weak());
        self.last_id += 1;
        vec![ended.end(id, weak), Event::Started { id: self.last_id }]
    }

    /// Forgets everything but the phrase numbers, the phrase in progress included. The next
    /// frame may have any time.
    pub fn clear(&mut self) {
        *self = Self {
            last_id: self.last_id,
            ..Self::default()
        };
    }

    /// Ends the phrase when the mouth has stopped, or offers it for a preview.
    fn check_phrase(&mut self, now: f64, events: &mut Vec<Event>) {
        let Some(phrase) = &mut self.phrase else {
            return;
        };
        let weak = phrase.is_weak();
        let gone = self.last_seen.is_none_or(|seen| now - seen > 0.45);
        let still = now - phrase.last_motion > if weak { 1.45 } else { 0.98 };
        let long = now - phrase.crops[0].0 >= 17.8;
        if gone || still || long {
            self.smooth_tail();
            let mut phrase = self.phrase.take().expect("a phrase is in progress");
            let end = phrase.last_motion + 0.33;
            while phrase.crops.len() > 10 && phrase.crops.last().is_some_and(|crop| crop.0 > end) {
                phrase.crops.pop();
            }
            events.push(phrase.end(self.last_id, weak));
            self.clear();
            self.last_frame = Some(now);
        } else if !weak
            && now - phrase.last_preview >= 0.46
            && phrase.crops.len() >= 10
            && phrase.seconds() >= 0.76
        {
            phrase.last_preview = now;
            events.push(Event::Preview {
                id: self.last_id,
                crops: phrase.crops.clone(),
            });
        }
    }

    /// How much the mouth has moved in the last 0.19 s, relative to the eye distance.
    fn motion(&mut self, now: f64, face: &Face) -> f64 {
        let span = f64::from(face.eye_distance).max(1.0);
        self.samples.push_back((
            now,
            f64::from(face.lip_opening) / span,
            f64::from(face.mouth_width) / span,
        ));
        while self.samples.len() > 12 || self.samples[0].0 < now - 0.19 {
            self.samples.pop_front();
        }
        if self.samples.len() < 3 {
            return 0.0;
        }
        let range = |value: fn(&(f64, f64, f64)) -> f64| {
            let values = self.samples.iter().map(value);
            values.clone().fold(f64::MIN, f64::max) - values.fold(f64::MAX, f64::min)
        };
        range(|sample| sample.1).max(0.58 * range(|sample| sample.2))
    }

    /// Adds a frame, cropped with its own anchors for now, and redoes the crop of the frame that
    /// has just become the middle of a whole window.
    fn remember(&mut self, now: f64, image: Image, anchors: Anchors, crop: Arc<Crop>) {
        if let Some(phrase) = &mut self.phrase {
            phrase.crops.push((now, crop));
        } else {
            self.before.push_back((now, crop));
            while self.before.len() > 22 || self.before[0].0 < now - 0.48 {
                self.before.pop_front();
            }
        }
        if self.recent.len() == WINDOW {
            self.recent.pop_front();
        }
        self.recent.push_back(Recent {
            seconds: now,
            image,
            anchors,
        });
        let frames = self.recent.len();
        if frames >= 3 && !frames.is_multiple_of(2) {
            self.smooth(frames / 2, frames / 2);
        }
    }

    /// Redoes the crops of the newest frames, whose windows would have needed later frames,
    /// with the widest window there is. The last frame keeps its own anchors.
    fn smooth_tail(&mut self) {
        let frames = self.recent.len();
        for frame in frames.div_ceil(2)..frames.saturating_sub(1) {
            self.smooth(frame, frames - 1 - frame);
        }
    }

    /// Redoes the crop of a recent frame with the anchors of `reach` frames on each side.
    fn smooth(&mut self, frame: usize, reach: usize) {
        let recent = &self.recent[frame];
        let window = self.recent.range(frame - reach..=frame + reach);
        let anchors = smooth(window.map(|recent| &recent.anchors), &recent.anchors);
        // The frame may be older than the phrase, or than what is kept before one.
        let same = |kept: &&mut TimedCrop| kept.0 == recent.seconds;
        let kept = match &mut self.phrase {
            Some(phrase) => phrase.crops.iter_mut().rev().take(WINDOW).find(same),
            None => self.before.iter_mut().rev().take(WINDOW).find(same),
        };
        if let Some(kept) = kept {
            kept.1 = Arc::new(crop(&recent.image, &anchors));
        }
    }
}

/// The crops at 25 frames a second: for each time, the one captured closest to it.
pub fn at_25_fps(crops: &[TimedCrop]) -> Vec<Arc<Crop>> {
    let (Some(first), Some(last)) = (crops.first(), crops.last()) else {
        return vec![];
    };
    // Counted and stepped as NumPy's arange does, so that ties fall the same way.
    let count = ((last.0 + 0.02 - first.0) / FRAME_SECONDS).ceil() as usize;
    let step = (first.0 + FRAME_SECONDS) - first.0;
    let mut nearest = 0;
    (0..count.min(MOST_FRAMES))
        .map(|frame| {
            let time = first.0 + frame as f64 * step;
            while nearest + 1 < crops.len()
                && (crops[nearest + 1].0 + crops[nearest].0) / 2.0 < time
            {
                nearest += 1;
            }
            crops[nearest].1.clone()
        })
        .collect()
}

/// The model's input: the middle of each crop, normalised.
pub fn clip(crops: &[Arc<Crop>]) -> Clip {
    let margin = (CROP_SIDE - CROP) / 2;
    let stream = |pixels: fn(&Crop) -> &[u8]| {
        let mut values = Vec::with_capacity(crops.len() * CROP * CROP);
        for crop in crops {
            for row in pixels(crop).chunks_exact(CROP_SIDE).skip(margin).take(CROP) {
                let row = &row[margin..margin + CROP];
                values.extend(row.iter().map(|&x| (f32::from(x) / 255.0 - 0.421) / 0.165));
            }
        }
        Some(values)
    };
    Clip {
        lip: stream(|crop| &crop.lip),
        face: stream(|crop| &crop.face),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FPS: f64 = 30.0;
    const STILL: f32 = 4.0;

    /// Feeds a capture synthetic frames and keeps what it says, without the face events.
    #[derive(Default)]
    struct Camera {
        capture: Capture,
        frames: u32,
        events: Vec<(f64, Event)>,
        faces: Vec<(f64, bool, bool)>,
    }

    impl Camera {
        fn now(&self) -> f64 {
            f64::from(self.frames) / FPS
        }

        fn frame(&mut self, opening: Option<f32>) {
            self.frames += 1;
            let now = self.now();
            let image = Image {
                width: 32,
                height: 32,
                pixels: vec![200; 32 * 32],
            };
            let face = opening.map(|lip_opening| Face {
                anchors: [[10.0, 10.0], [20.0, 10.0], [15.0, 17.0], [15.0, 21.0]],
                lip_opening,
                mouth_width: 50.0,
                eye_distance: 100.0,
            });
            let events = self.capture.frame(now, image, face.as_ref());
            self.keep(now, events);
        }

        fn keep(&mut self, now: f64, events: Vec<Event>) {
            for event in events {
                if let Event::Face { id, found, .. } = event {
                    self.faces.push((now, found, id.is_some()));
                } else {
                    self.events.push((now, event));
                }
            }
        }

        fn frames(&mut self, seconds: f64, mut opening: impl FnMut(u32) -> Option<f32>) {
            for i in 0..(seconds * FPS).round() as u32 {
                self.frame(opening(i));
            }
        }

        fn still(&mut self, seconds: f64) {
            self.frames(seconds, |_| Some(STILL));
        }

        fn talk(&mut self, seconds: f64) {
            self.frames(seconds, |i| Some(if i % 4 < 2 { 12.0 } else { STILL }));
        }

        fn finish(&mut self) {
            let events = self.capture.finish();
            self.keep(self.now(), events);
        }

        fn started(&self) -> Vec<f64> {
            let started =
                |(at, event): &(f64, Event)| matches!(event, Event::Started { .. }).then_some(*at);
            self.events.iter().filter_map(started).collect()
        }

        /// When each phrase ended, its number, its first and last crop time, and if it is
        /// readable.
        fn ended(&self) -> Vec<(f64, u64, f64, f64, bool)> {
            let ended = |(at, event): &(f64, Event)| match event {
                Event::Ended {
                    id,
                    crops,
                    readable,
                } => Some((
                    *at,
                    *id,
                    crops.first().unwrap().0,
                    crops.last().unwrap().0,
                    *readable,
                )),
                _ => None,
            };
            self.events.iter().filter_map(ended).collect()
        }
    }

    fn near(found: f64, expected: f64) {
        assert!(
            (found - expected).abs() < 1.5 / FPS,
            "{found}, not {expected}"
        );
    }

    #[test]
    fn a_still_mouth_is_no_phrase() {
        let mut camera = Camera::default();
        camera.still(4.0);
        assert!(camera.events.is_empty());
        assert!(camera.faces.iter().all(|face| face.1 && !face.2));
    }

    #[test]
    fn a_phrase_keeps_what_came_before_it_and_ends_after_the_mouth_stops() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(2.0);
        camera.still(2.0);
        let started = camera.started();
        assert_eq!(started.len(), 1);
        // The second frame that moved.
        near(started[0], 1.0 + 2.0 / FPS);
        let ended = camera.ended();
        assert_eq!(ended.len(), 1);
        let (at, id, first, last, readable) = ended[0];
        assert_eq!((id, readable), (1, true));
        near(first, started[0] - 0.48);
        // The mouth was last open two frames before the end, and movement is measured over 0.19 s,
        // five frames.
        let moved = 3.0 + 3.0 / FPS;
        near(at, moved + 0.98 + 1.0 / FPS);
        near(last, moved + 0.33);
        assert_eq!(camera.capture.current(), None);
    }

    #[test]
    fn one_moving_frame_does_not_start_a_phrase() {
        let mut camera = Camera::default();
        camera.still(1.0);
        // The second frame would see the same movement, had the face not been gone so long that
        // the measurement starts again.
        camera.frame(Some(STILL + 3.5));
        camera.frames(0.4, |_| None);
        camera.still(1.0);
        assert!(camera.started().is_empty());
    }

    #[test]
    fn a_short_movement_is_weak_and_waits_longer() {
        let mut camera = Camera::default();
        camera.still(1.0);
        // One small step: the range falls below the threshold when it is 0.19 s old.
        camera.frames(3.0, |_| Some(STILL + 3.5));
        let (at, _, _, _, readable) = camera.ended()[0];
        assert!(!readable);
        let last_motion = 1.0 + 0.19;
        near(at, last_motion + 1.45);
    }

    #[test]
    fn a_phrase_ends_when_the_face_goes() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(1.0);
        camera.frames(1.0, |_| None);
        let (at, _, _, last, readable) = camera.ended()[0];
        near(at, 2.0 + 0.45 + 1.0 / FPS);
        assert!((last - 2.0).abs() < 1e-9);
        assert!(readable);
        assert!(!camera.faces.last().unwrap().1);
    }

    #[test]
    fn a_long_phrase_is_cut_and_the_next_one_starts() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(20.0);
        let (at, id, first, last, readable) = camera.ended()[0];
        assert_eq!((id, readable), (1, true));
        near(at - first, 17.8);
        assert_eq!(last, at);
        assert_eq!(camera.capture.current(), Some(2));
    }

    #[test]
    fn frames_that_stop_coming_end_the_phrase_at_the_next_one() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(1.0);
        camera.frames += (0.8 * FPS) as u32;
        camera.frame(Some(STILL));
        let (_, id, _, last, readable) = camera.ended()[0];
        assert_eq!((id, readable), (1, true));
        assert!((last - 2.0).abs() < 1e-9);
    }

    #[test]
    fn previews_come_every_half_second_once_there_is_enough() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(3.0);
        let previews: Vec<(f64, f64)> = camera
            .events
            .iter()
            .filter_map(|(at, event)| match event {
                Event::Preview { crops, .. } => {
                    assert!(crops.len() >= 10);
                    Some((*at, crops.last().unwrap().0 - crops[0].0))
                }
                _ => None,
            })
            .collect();
        near(previews[0].0 - camera.started()[0], 0.46);
        assert!(previews[0].1 >= 0.76);
        assert!(previews.len() >= 5);
        for pair in previews.windows(2) {
            near(pair[1].0 - pair[0].0, 0.47);
        }
    }

    #[test]
    fn finishing_keeps_every_frame_and_clearing_drops_the_phrase() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(1.0);
        camera.finish();
        let (_, id, _, last, readable) = camera.ended()[0];
        assert_eq!((id, last, readable), (1, camera.now(), true));
        assert_eq!(camera.faces.last().unwrap(), &(2.0, false, false));

        camera.still(1.0);
        camera.talk(1.0);
        assert_eq!(camera.capture.current(), Some(2));
        camera.capture.clear();
        assert_eq!(
            (camera.capture.current(), camera.capture.last_id()),
            (None, 2)
        );
        camera.finish();
        assert_eq!(camera.ended().len(), 1);

        // Finishing at once: the phrase is too short to read.
        camera.still(1.0);
        while camera.capture.current().is_none() {
            camera.talk(1.0 / FPS * 4.0);
        }
        camera.finish();
        let (_, id, _, _, readable) = camera.ended()[1];
        assert_eq!((id, readable), (3, false));
    }

    #[test]
    fn a_phrase_can_be_ended_in_the_past() {
        let mut camera = Camera::default();
        camera.still(1.0);
        camera.talk(3.0);
        let events = camera.capture.split(2.5);
        camera.keep(camera.now(), events);
        let (_, id, first, last, readable) = camera.ended()[0];
        assert_eq!((id, readable), (1, true));
        near(first, camera.started()[0] - 0.48);
        near(last, 2.5);
        // The rest is a phrase of its own, with no frame lost or doubled between them.
        assert_eq!(camera.capture.current(), Some(2));
        camera.talk(0.5);
        camera.finish();
        let (_, id, next, last_of_all, readable) = camera.ended()[1];
        assert_eq!((id, readable), (2, true));
        near(next - last, 1.0 / FPS);
        assert_eq!(last_of_all, camera.now());

        // Not inside a phrase.
        assert!(camera.capture.split(camera.now()).is_empty());
        camera.talk(1.0);
        assert!(camera.capture.split(1.0).is_empty());
        assert!(camera.capture.split(camera.now() + 1.0).is_empty());
        assert_eq!(camera.capture.current(), Some(3));
    }

    #[test]
    fn a_frame_from_the_past_is_ignored_until_cleared() {
        let mut capture = Capture::default();
        let image = Image {
            width: 1,
            height: 1,
            pixels: vec![0],
        };
        assert_eq!(capture.frame(10.0, image.clone(), None).len(), 1);
        assert!(capture.frame(10.0, image.clone(), None).is_empty());
        assert!(capture.frame(9.0, image.clone(), None).is_empty());
        capture.clear();
        assert_eq!(capture.frame(9.0, image, None).len(), 1);
    }

    #[test]
    fn face_events_come_at_most_30_times_a_second() {
        let mut capture = Capture::default();
        let image = Image {
            width: 1,
            height: 1,
            pixels: vec![0],
        };
        let events: usize = (0..120)
            .map(|i| {
                capture
                    .frame(f64::from(i) / 60.0, image.clone(), None)
                    .len()
            })
            .sum();
        assert!((58..=62).contains(&events), "{events}");
    }

    /// A phrase whose anchors jump: each crop ends up as `smooth` over the widest centred window
    /// makes it, whichever frames came later.
    #[test]
    fn crops_are_smoothed_over_centred_windows() {
        let pixels: Vec<u8> = (0..200 * 200)
            .map(|i| ((i % 200) + (i / 200) / 2) as u8)
            .collect();
        let image = Image {
            width: 200,
            height: 200,
            pixels,
        };
        let anchors: Vec<Anchors> = (0..20)
            .map(|i| {
                let jitter = [0.0, 2.0, -1.0, 1.5, -2.5][i % 5];
                [
                    [70.0 + jitter, 70.0],
                    [130.0, 70.0 - jitter],
                    [100.0, 115.0 + jitter],
                    [100.0 - jitter, 140.0],
                ]
            })
            .collect();
        let mut capture = Capture::default();
        for (i, anchors) in anchors.iter().enumerate() {
            let face = Face {
                anchors: *anchors,
                lip_opening: if i % 4 < 2 { 12.0 } else { 4.0 },
                mouth_width: 50.0,
                eye_distance: 60.0,
            };
            capture.frame(i as f64 * 0.04, image.clone(), Some(&face));
        }
        let events = capture.finish();
        let Event::Ended { crops, .. } = &events[0] else {
            panic!("{events:?}");
        };
        // Nothing came more than 0.48 s before the phrase, so it has every frame.
        assert_eq!(crops.len(), 20);
        for (i, (_, found)) in crops.iter().enumerate() {
            let reach = 6.min(i).min(19 - i);
            let smoothed = smooth(&anchors[i - reach..=i + reach], &anchors[i]);
            assert_eq!(**found, crop(&image, &smoothed), "frame {i}");
        }
    }

    fn numbered(times: &[f64]) -> Vec<TimedCrop> {
        let crop = |number: usize| Crop {
            lip: vec![number as u8; CROP_SIDE * CROP_SIDE],
            face: vec![0; CROP_SIDE * CROP_SIDE],
        };
        let numbered = times.iter().enumerate();
        numbered
            .map(|(i, &time)| (time, Arc::new(crop(i))))
            .collect()
    }

    #[test]
    fn resampling_takes_the_nearest_frame() {
        let numbers = |times: &[f64]| -> Vec<u8> {
            at_25_fps(&numbered(times))
                .iter()
                .map(|crop| crop.lip[0])
                .collect()
        };
        assert!(numbers(&[]).is_empty());
        assert_eq!(numbers(&[5.0]), [0]);
        // 25 fps stays as it is, and a gap repeats its closest frames.
        assert_eq!(numbers(&[1.0, 1.04, 1.08, 1.12]), [0, 1, 2, 3]);
        assert_eq!(numbers(&[1.0, 1.04, 1.17, 1.21]), [0, 1, 1, 2, 2, 3]);
        // 50 fps loses every other frame.
        let fast: Vec<f64> = (0..9).map(|i| f64::from(i) * 0.02).collect();
        assert_eq!(numbers(&fast), [0, 2, 4, 6, 8]);
        // 600 frames at 25 fps are cut to 490.
        let long: Vec<f64> = (0..600).map(|i| f64::from(i) * 0.04).collect();
        assert_eq!(numbers(&long).len(), 490);
    }

    #[test]
    fn the_model_gets_the_middle_of_each_crop() {
        let mut crop = Crop {
            lip: vec![255; CROP_SIDE * CROP_SIDE],
            face: vec![0; CROP_SIDE * CROP_SIDE],
        };
        // The first pixel of the middle.
        crop.face[4 * CROP_SIDE + 4] = 255;
        let clip = clip(&[Arc::new(crop)]);
        let (white, black) = ((1.0 - 0.421) / 0.165, -0.421 / 0.165);
        assert_eq!(clip.frames().unwrap(), 1);
        assert_eq!(clip.lip.unwrap(), vec![white; CROP * CROP]);
        let face = clip.face.unwrap();
        assert_eq!(
            (face[0], face[1], face[CROP * CROP - 1]),
            (white, black, black)
        );
    }
}
