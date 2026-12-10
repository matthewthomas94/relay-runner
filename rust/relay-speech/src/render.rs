//! `relay-speech render`: record a Digests script as one audio file (RR-624).
//!
//! ```text
//! relay-speech render --script <script.json> --out <dir>
//! ```
//!
//! The script is `{title, dialogue: [{speaker, text}], chapters: [{title,
//! turnIndex}]}`. Each turn is spoken in the voice of its `speaker` label,
//! `isabella` or `puck`, whatever its position. The turns are levelled, joined
//! with a pause at each speaker change and a longer one before a chapter, and
//! written to `<dir>/audio.m4a` (AAC, 24 kHz mono). `<dir>/timings.json` holds
//! where each turn and chapter falls in that file, in seconds:
//!
//! ```text
//! {"title": …, "duration": …,
//!  "turns": [{"speaker": …, "start": …, "end": …}],
//!  "chapters": [{"title": …, "turnIndex": …, "start": …}]}
//! ```
//!
//! Both files are written under `.partial` names and renamed at the end,
//! `timings.json` last and never beside audio it does not describe, so its
//! presence means the render finished. Each finished turn prints
//! `{"turn": n, "of": total}` on stdout, `n` counting from 1. A failure
//! exits 1 with the reason on stderr.
//!
//! This is a process of its own with its own copy of the model: it shares
//! nothing with the running speech service, opens no socket and no audio
//! device, and runs at a lower priority so a live reply gets the processor
//! first.

use std::fs::File;
use std::io::{BufWriter, Seek, SeekFrom, Write};
use std::path::Path;
use std::time::Duration;

use serde_json::{Value, json};

use crate::agents;
use crate::kokoro::{self, Kokoro, SAMPLE_RATE};
use crate::remote_audio;
use crate::sentences::sentence_chunks;
use crate::synth::{to_pcm16, wav_header};

/// The hosts of a digest. The voices are theirs in `agents::AGENT_VOICES`.
const HOSTS: [&str; 2] = ["isabella", "puck"];
/// 200 ms of silence where the speaker changes.
const SPEAKER_CHANGE_PAUSE: usize = SAMPLE_RATE as usize / 5;
/// 400 ms of silence before a turn that starts a chapter.
const CHAPTER_PAUSE: usize = SAMPLE_RATE as usize * 2 / 5;
/// Every turn's speech is brought to this RMS, -20 dBFS: about the -19 LUFS
/// mono podcasts are mastered to. Kokoro gives about 0.15 with peaks above
/// full scale, so this also makes room for those peaks.
const TARGET_RMS: f64 = 0.1;
/// No sample goes above -1 dBFS; a turn that would is left quieter instead.
const PEAK_CEILING: f64 = 0.89;
const ENCODE_TIMEOUT: Duration = Duration::from_secs(600);

#[derive(Debug, PartialEq)]
struct Turn {
    speaker: String,
    voice: &'static str,
    text: String,
}

#[derive(Debug, PartialEq)]
struct Chapter {
    title: String,
    turn_index: usize,
}

#[derive(Debug, PartialEq)]
struct Script {
    title: String,
    turns: Vec<Turn>,
    chapters: Vec<Chapter>,
}

/// Where a turn's speech lies in the recording, in samples.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Span {
    start: usize,
    end: usize,
}

/// The voice of the host with this `speaker` label.
fn host_voice(speaker: &str) -> Option<&'static str> {
    HOSTS
        .contains(&speaker)
        .then(|| agents::voice_for_agent(speaker))
}

fn parse_script(json: &str) -> Result<Script, String> {
    let script: Value =
        serde_json::from_str(json).map_err(|error| format!("the script is not JSON: {error}"))?;
    let dialogue = script["dialogue"]
        .as_array()
        .filter(|dialogue| !dialogue.is_empty())
        .ok_or("the script has no dialogue")?;
    let mut turns = Vec::with_capacity(dialogue.len());
    for (index, turn) in dialogue.iter().enumerate() {
        let number = index + 1;
        let speaker = turn["speaker"]
            .as_str()
            .ok_or_else(|| format!("turn {number} has no speaker"))?;
        let voice = host_voice(speaker).ok_or_else(|| {
            format!("turn {number} has an unknown speaker {speaker:?}: expected isabella or puck")
        })?;
        let text = turn["text"]
            .as_str()
            .filter(|text| !sentence_chunks(text).is_empty())
            .ok_or_else(|| format!("turn {number} has no text"))?;
        turns.push(Turn {
            speaker: speaker.to_string(),
            voice,
            text: text.to_string(),
        });
    }
    let mut chapters = Vec::new();
    for (index, chapter) in script["chapters"]
        .as_array()
        .into_iter()
        .flatten()
        .enumerate()
    {
        let number = index + 1;
        let turn_index = chapter["turnIndex"]
            .as_u64()
            .map(|turn| turn as usize)
            .filter(|turn| *turn < turns.len())
            .ok_or_else(|| format!("chapter {number} does not start at a turn of the dialogue"))?;
        chapters.push(Chapter {
            title: chapter["title"].as_str().unwrap_or_default().to_string(),
            turn_index,
        });
    }
    Ok(Script {
        title: script["title"].as_str().unwrap_or_default().to_string(),
        turns,
        chapters,
    })
}

/// The silence before turn `index`, in samples. The recording starts with
/// speech, and one speaker carrying on is joined as sentences are.
fn pause_before(script: &Script, index: usize) -> usize {
    if index == 0 {
        0
    } else if script
        .chapters
        .iter()
        .any(|chapter| chapter.turn_index == index)
    {
        CHAPTER_PAUSE
    } else if script.turns[index].speaker != script.turns[index - 1].speaker {
        SPEAKER_CHANGE_PAUSE
    } else {
        0
    }
}

/// How loud the speech in `samples` is: the RMS of the 50 ms blocks within
/// 10 dB of the average block, so the pauses inside a turn do not count
/// against it and a one-word turn measures like a long one.
fn speech_rms(samples: &[f32]) -> f64 {
    let powers: Vec<f64> = samples
        .chunks(SAMPLE_RATE as usize / 20)
        .map(|block| {
            let sum: f64 = block.iter().map(|sample| f64::from(*sample).powi(2)).sum();
            sum / block.len() as f64
        })
        .collect();
    let mean = |powers: &[f64]| powers.iter().sum::<f64>() / powers.len().max(1) as f64;
    let gate = mean(&powers) / 10.0;
    let speech: Vec<f64> = powers.into_iter().filter(|power| *power >= gate).collect();
    mean(&speech).sqrt()
}

/// Bring a turn to `TARGET_RMS`, or as near as `PEAK_CEILING` allows.
fn level(samples: &mut [f32]) {
    let rms = speech_rms(samples);
    let peak = samples
        .iter()
        .fold(0.0_f64, |peak, sample| peak.max(f64::from(sample.abs())));
    if rms == 0.0 {
        return;
    }
    let gain = (TARGET_RMS / rms).min(PEAK_CEILING / peak) as f32;
    for sample in samples {
        *sample *= gain;
    }
}

fn write_pcm(pcm: &mut impl Write, samples: &[i16]) -> std::io::Result<()> {
    for sample in samples {
        pcm.write_all(&sample.to_le_bytes())?;
    }
    Ok(())
}

/// Speak every turn and write the stitched recording to `pcm` as 16-bit
/// samples, one turn in memory at a time. `speak(text, voice)` gives the
/// samples of one sentence. Returns where each turn landed.
fn record(
    script: &Script,
    mut speak: impl FnMut(&str, &str) -> Result<Vec<f32>, String>,
    pcm: &mut impl Write,
    progress: &mut impl Write,
) -> Result<Vec<Span>, String> {
    let total = script.turns.len();
    let mut spans = Vec::with_capacity(total);
    let mut written = 0;
    for (index, turn) in script.turns.iter().enumerate() {
        let number = index + 1;
        let mut samples = Vec::new();
        // Split as live speech is, and joined as it is: without a gap.
        for sentence in sentence_chunks(&turn.text) {
            let spoken =
                speak(&sentence, turn.voice).map_err(|error| format!("turn {number}: {error}"))?;
            samples.extend_from_slice(&spoken);
        }
        if samples.is_empty() {
            return Err(format!("turn {number} gave no audio"));
        }
        level(&mut samples);
        let samples = to_pcm16(&samples).map_err(|error| format!("turn {number}: {error}"))?;
        let pause = pause_before(script, index);
        write_pcm(pcm, &vec![0; pause])
            .and_then(|()| write_pcm(pcm, &samples))
            .map_err(|error| format!("could not write the recording: {error}"))?;
        let start = written + pause;
        written = start + samples.len();
        spans.push(Span {
            start,
            end: written,
        });
        // The daemon reads these as they come; a closed pipe is not a failure.
        let _ = writeln!(progress, "{}", json!({"turn": number, "of": total}));
        let _ = progress.flush();
    }
    Ok(spans)
}

fn seconds(samples: usize) -> f64 {
    samples as f64 / f64::from(SAMPLE_RATE)
}

/// What `timings.json` holds.
fn timings(script: &Script, spans: &[Span]) -> Value {
    let turns: Vec<Value> = script
        .turns
        .iter()
        .zip(spans)
        .map(|(turn, span)| {
            json!({
                "speaker": turn.speaker,
                "start": seconds(span.start),
                "end": seconds(span.end),
            })
        })
        .collect();
    let chapters: Vec<Value> = script
        .chapters
        .iter()
        .map(|chapter| {
            json!({
                "title": chapter.title,
                "turnIndex": chapter.turn_index,
                "start": seconds(spans[chapter.turn_index].start),
            })
        })
        .collect();
    json!({
        "title": script.title,
        "duration": seconds(spans.last().map_or(0, |span| span.end)),
        "turns": turns,
        "chapters": chapters,
    })
}

/// Record `script` into `out`: the WAV is streamed to disk, encoded, and the
/// finished files are renamed into place.
fn render(
    script: &Script,
    out: &Path,
    speak: impl FnMut(&str, &str) -> Result<Vec<f32>, String>,
    progress: &mut impl Write,
) -> Result<(), String> {
    std::fs::create_dir_all(out)
        .map_err(|error| format!("could not create {}: {error}", out.display()))?;
    let wav = out.join("audio.wav.partial");
    let audio = out.join("audio.m4a.partial");
    let timing = out.join("timings.json.partial");
    let result = (|| {
        let write_failed =
            |error: std::io::Error| format!("could not write the recording: {error}");
        let mut pcm = BufWriter::new(File::create(&wav).map_err(write_failed)?);
        // The length is known once every turn is spoken; the header is rewritten then.
        pcm.write_all(&wav_header(SAMPLE_RATE, 0))
            .map_err(write_failed)?;
        let spans = record(script, speak, &mut pcm, progress)?;
        let samples = spans.last().map_or(0, |span| span.end);
        pcm.seek(SeekFrom::Start(0))
            .and_then(|_| pcm.write_all(&wav_header(SAMPLE_RATE, samples)))
            .and_then(|()| pcm.flush())
            .map_err(write_failed)?;
        drop(pcm);

        remote_audio::convert(&wav, &audio, "m4af", ENCODE_TIMEOUT)
            .map_err(|reason| format!("could not encode audio.m4a: {reason}"))?;
        std::fs::write(&timing, format!("{:#}\n", timings(script, &spans)))
            .map_err(|error| format!("could not write timings.json: {error}"))?;

        // Timings from an earlier render must not sit beside the new audio.
        let timings_path = out.join("timings.json");
        match std::fs::remove_file(&timings_path) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error),
            _ => Ok(()),
        }
        .and_then(|()| std::fs::rename(&audio, out.join("audio.m4a")))
        .and_then(|()| std::fs::rename(&timing, timings_path))
        .map_err(|error| format!("could not finish the files in {}: {error}", out.display()))
    })();
    for partial in [&wav, &audio, &timing] {
        let _ = std::fs::remove_file(partial);
    }
    result
}

/// The `render` command: read the script, load Kokoro and record.
pub fn run(script: &Path, out: &Path) -> Result<(), String> {
    let json = std::fs::read_to_string(script)
        .map_err(|error| format!("could not read {}: {error}", script.display()))?;
    let script = parse_script(&json)?;
    // A live reply's synthesis comes first.
    // SAFETY: setpriority has no preconditions; a refusal leaves the priority as it was.
    unsafe { libc::setpriority(libc::PRIO_PROCESS, 0, 10) };
    let (model, voices) = kokoro::find_model()
        .ok_or("the Kokoro model was not found; open Relay Runner to finish setup")?;
    let kokoro = Kokoro::load(&model, &voices)
        .map_err(|error| format!("could not load the Kokoro model: {error}"))?;
    render(
        &script,
        out,
        |text, voice| kokoro.create(text, voice),
        &mut std::io::stdout().lock(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const FIXTURE: &str = include_str!("../tests/digest_script.json");
    /// What the stand-in voice gives for every sentence: half a second.
    const SENTENCE: usize = 12_000;

    /// A steady tone per sentence, at a different level for each voice.
    fn tone(voice: &str) -> Vec<f32> {
        let amplitude = if voice == "am_puck" { 0.6 } else { 0.05 };
        (0..SENTENCE)
            .map(|index| amplitude * (index as f32 * 0.2).sin())
            .collect()
    }

    fn script(turns: &[(&str, &str)], chapters: &[usize]) -> Script {
        Script {
            title: "Test".into(),
            turns: turns
                .iter()
                .map(|(speaker, text)| Turn {
                    speaker: speaker.to_string(),
                    voice: host_voice(speaker).unwrap(),
                    text: text.to_string(),
                })
                .collect(),
            chapters: chapters
                .iter()
                .map(|turn_index| Chapter {
                    title: format!("Chapter at {turn_index}"),
                    turn_index: *turn_index,
                })
                .collect(),
        }
    }

    fn samples(pcm: &[u8]) -> Vec<i16> {
        pcm.chunks_exact(2)
            .map(|pair| i16::from_le_bytes([pair[0], pair[1]]))
            .collect()
    }

    #[test]
    fn the_fixture_parses_with_voices_by_speaker_label() {
        let script = parse_script(FIXTURE).unwrap();
        assert_eq!(script.title, "Why sourdough rises");
        let voices: Vec<&str> = script.turns.iter().map(|turn| turn.voice).collect();
        // Turns three and four are both Isabella's: the label decides, not the position.
        assert_eq!(
            voices,
            [
                "bf_isabella",
                "am_puck",
                "bf_isabella",
                "bf_isabella",
                "am_puck",
                "bf_isabella"
            ]
        );
        assert_eq!(
            script.chapters,
            [
                Chapter {
                    title: "The starter".into(),
                    turn_index: 0
                },
                Chapter {
                    title: "The rise".into(),
                    turn_index: 4
                },
            ]
        );
    }

    #[test]
    fn a_script_the_hosts_cannot_read_is_refused() {
        let refusal = |json: &str| parse_script(json).unwrap_err();
        assert!(refusal("{").starts_with("the script is not JSON"));
        assert_eq!(refusal(r#"{"dialogue": []}"#), "the script has no dialogue");
        // George has a voice, but he does not host a digest.
        assert_eq!(
            refusal(r#"{"dialogue": [{"speaker": "george", "text": "Hello."}]}"#),
            r#"turn 1 has an unknown speaker "george": expected isabella or puck"#
        );
        assert_eq!(
            refusal(r#"{"dialogue": [{"speaker": "Puck", "text": "Hello."}]}"#),
            r#"turn 1 has an unknown speaker "Puck": expected isabella or puck"#
        );
        assert_eq!(
            refusal(
                r#"{"dialogue": [{"speaker": "puck", "text": "Hi."}, {"speaker": "puck", "text": " "}]}"#
            ),
            "turn 2 has no text"
        );
        assert_eq!(
            refusal(
                r#"{"dialogue": [{"speaker": "puck", "text": "Hi."}], "chapters": [{"title": "Late", "turnIndex": 1}]}"#
            ),
            "chapter 1 does not start at a turn of the dialogue"
        );
    }

    #[test]
    fn pauses_follow_speaker_changes_and_chapters() {
        let script = script(
            &[
                ("isabella", "One."),
                ("puck", "Two."),
                ("puck", "Three."),
                ("puck", "Four."),
                ("isabella", "Five."),
            ],
            &[0, 3, 4],
        );
        let pauses: Vec<usize> = (0..5).map(|index| pause_before(&script, index)).collect();
        assert_eq!(
            pauses,
            [
                0,                    // the recording starts with speech, chapter or not
                SPEAKER_CHANGE_PAUSE, // Isabella to Puck
                0,                    // Puck carries on
                CHAPTER_PAUSE,        // a chapter, same speaker
                CHAPTER_PAUSE,        // a chapter outranks the speaker change
            ]
        );
        assert_eq!((SPEAKER_CHANGE_PAUSE, CHAPTER_PAUSE), (4_800, 9_600));
    }

    #[test]
    fn turns_are_stitched_where_the_timings_say() {
        let script = script(
            &[
                ("isabella", "One. Two."),
                ("puck", "Three?"),
                ("puck", "Four."),
                ("isabella", "Five."),
            ],
            &[0, 3],
        );
        let mut spoken = Vec::new();
        let (mut pcm, mut progress) = (Vec::new(), Vec::new());
        let spans = record(
            &script,
            |text, voice| {
                spoken.push((text.to_string(), voice.to_string()));
                Ok(tone(voice))
            },
            &mut pcm,
            &mut progress,
        )
        .unwrap();

        // Each sentence is spoken in its turn's voice; Puck keeps his for two turns running.
        let spoken: Vec<(&str, &str)> = spoken
            .iter()
            .map(|(text, voice)| (text.as_str(), voice.as_str()))
            .collect();
        assert_eq!(
            spoken,
            [
                ("One.", "bf_isabella"),
                ("Two.", "bf_isabella"),
                ("Three?", "am_puck"),
                ("Four.", "am_puck"),
                ("Five.", "bf_isabella"),
            ]
        );

        let span = |start, length| Span {
            start,
            end: start + length,
        };
        let second = 2 * SENTENCE + SPEAKER_CHANGE_PAUSE;
        let third = second + SENTENCE;
        let fourth = third + SENTENCE + CHAPTER_PAUSE;
        assert_eq!(
            spans,
            [
                span(0, 2 * SENTENCE),
                span(second, SENTENCE),
                span(third, SENTENCE),
                span(fourth, SENTENCE),
            ]
        );

        // The recording is exactly the turns and the pauses, and each pause is silence.
        let pcm = samples(&pcm);
        assert_eq!(pcm.len(), fourth + SENTENCE);
        assert!(pcm[2 * SENTENCE..second].iter().all(|sample| *sample == 0));
        assert!(
            pcm[third + SENTENCE..fourth]
                .iter()
                .all(|sample| *sample == 0)
        );
        for span in &spans {
            assert!(pcm[span.start..span.end].iter().any(|sample| *sample != 0));
        }

        // One line per finished turn.
        let progress: Vec<Value> = String::from_utf8(progress)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        let expected: Vec<Value> = (1..=4).map(|turn| json!({"turn": turn, "of": 4})).collect();
        assert_eq!(progress, expected);

        assert_eq!(
            timings(&script, &spans),
            json!({
                "title": "Test",
                "duration": 3.1,
                "turns": [
                    {"speaker": "isabella", "start": 0.0, "end": 1.0},
                    {"speaker": "puck", "start": 1.2, "end": 1.7},
                    {"speaker": "puck", "start": 1.7, "end": 2.2},
                    {"speaker": "isabella", "start": 2.6, "end": 3.1},
                ],
                "chapters": [
                    {"title": "Chapter at 0", "turnIndex": 0, "start": 0.0},
                    {"title": "Chapter at 3", "turnIndex": 3, "start": 2.6},
                ],
            })
        );
    }

    #[test]
    fn a_turn_without_audio_or_with_a_failed_sentence_stops_the_recording() {
        let script = script(&[("isabella", "One."), ("puck", "Two.")], &[]);
        let (mut pcm, mut progress) = (Vec::new(), Vec::new());
        let silent = record(
            &script,
            |_, voice| {
                Ok(if voice == "am_puck" {
                    vec![]
                } else {
                    tone(voice)
                })
            },
            &mut pcm,
            &mut progress,
        );
        assert_eq!(silent.unwrap_err(), "turn 2 gave no audio");
        let failed = record(
            &script,
            |_, _| Err("synthesis_failed".into()),
            &mut pcm,
            &mut progress,
        );
        assert_eq!(failed.unwrap_err(), "turn 1: synthesis_failed");
        let invalid = record(
            &script,
            |_, _| Ok(vec![f32::NAN; 8]),
            &mut pcm,
            &mut progress,
        );
        assert_eq!(invalid.unwrap_err(), "turn 1: invalid_audio");
    }

    #[test]
    fn turns_come_out_equally_loud_and_never_clip() {
        // A quiet voice and a loud one, each with a pause inside the turn.
        let mut quiet = tone("bf_isabella");
        quiet.extend(vec![0.0; SENTENCE]);
        quiet.extend(tone("bf_isabella"));
        let mut loud = tone("am_puck");
        level(&mut quiet);
        level(&mut loud);
        assert!((speech_rms(&quiet) - TARGET_RMS).abs() < 0.001);
        assert!((speech_rms(&loud) - TARGET_RMS).abs() < 0.001);
        // The pause is not counted: the speech around it is as loud as the other turn's.
        assert!((speech_rms(&quiet[..SENTENCE]) - speech_rms(&loud)).abs() < 0.001);

        // A turn that is all peak cannot reach the target; it stops at the ceiling.
        let mut spiky = vec![0.0_f32; SENTENCE];
        for sample in spiky.iter_mut().step_by(400) {
            *sample = 0.2;
        }
        level(&mut spiky);
        let peak = spiky.iter().fold(0.0_f32, |peak, sample| peak.max(*sample));
        assert!((f64::from(peak) - PEAK_CEILING).abs() < 0.001);

        // Silence stays silence.
        let mut silence = vec![0.0_f32; SENTENCE];
        level(&mut silence);
        assert!(silence.iter().all(|sample| *sample == 0.0));
    }

    fn afinfo_seconds(path: &Path) -> f64 {
        let output = std::process::Command::new("/usr/bin/afinfo")
            .arg(path)
            .output()
            .unwrap();
        let info = String::from_utf8_lossy(&output.stdout).to_string();
        let duration = info
            .lines()
            .find_map(|line| line.strip_prefix("estimated duration: "))
            .unwrap_or_else(|| panic!("no duration in {info}"));
        duration.trim_end_matches(" sec").parse().unwrap()
    }

    #[test]
    fn the_fixture_renders_to_audio_that_matches_its_timings() {
        if !remote_audio::encoder_available() || !Path::new("/usr/bin/afinfo").exists() {
            return;
        }
        let out = std::env::temp_dir().join(format!("relay-speech-render-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&out);
        // A finished render is already there: it is replaced as a pair.
        std::fs::create_dir_all(&out).unwrap();
        std::fs::write(out.join("timings.json"), "stale").unwrap();
        let script = parse_script(FIXTURE).unwrap();
        let mut progress = Vec::new();
        render(&script, &out, |_, voice| Ok(tone(voice)), &mut progress).unwrap();

        let mut names: Vec<String> = std::fs::read_dir(&out)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        names.sort();
        assert_eq!(names, ["audio.m4a", "timings.json"]);
        assert_eq!(progress.iter().filter(|byte| **byte == b'\n').count(), 6);

        let timings: Value =
            serde_json::from_str(&std::fs::read_to_string(out.join("timings.json")).unwrap())
                .unwrap();
        // Ten sentences, three speaker changes and one chapter after the start.
        let expected = seconds(10 * SENTENCE + 3 * SPEAKER_CHANGE_PAUSE + CHAPTER_PAUSE);
        assert_eq!(timings["duration"].as_f64().unwrap(), expected);
        assert_eq!(timings["turns"].as_array().unwrap().len(), 6);
        assert_eq!(timings["turns"][5]["end"].as_f64().unwrap(), expected);
        assert_eq!(
            timings["chapters"][1]["start"],
            timings["turns"][4]["start"]
        );
        // The file plays for as long as the timings say, to within an AAC frame.
        let played = afinfo_seconds(&out.join("audio.m4a"));
        assert!(
            (played - expected).abs() < 0.05,
            "{played} s of audio for {expected} s of timings"
        );
        let _ = std::fs::remove_dir_all(out);
    }

    #[test]
    fn a_failed_render_leaves_no_file_that_looks_finished() {
        let out =
            std::env::temp_dir().join(format!("relay-speech-render-failed-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&out);
        let script = parse_script(FIXTURE).unwrap();
        let failure = render(
            &script,
            &out,
            |_, voice| {
                if voice == "am_puck" {
                    Err("synthesis_failed".into())
                } else {
                    Ok(tone(voice))
                }
            },
            &mut Vec::new(),
        );
        assert_eq!(failure.unwrap_err(), "turn 2: synthesis_failed");
        assert_eq!(std::fs::read_dir(&out).unwrap().count(), 0);
        let _ = std::fs::remove_dir_all(out);
    }
}
