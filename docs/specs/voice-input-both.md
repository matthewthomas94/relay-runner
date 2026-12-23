# Voice input from the microphone and the lips (RR-663)

**Status:** Implemented. `Sources/relay-runner/STT/PhraseArbiter.swift` holds the rules and their thresholds, `BothCapture.swift` one capture, `VoiceInputSwitch.swift` the choice between Voice, True Whisper and Both.

With **Both**, a recording listens and reads your lips at the same time. It is split into phrases, and each phrase comes from one of the two. The two texts are never mixed within a phrase.

## Which source is used

| Microphone | Lips | Used | Reason in the log |
|---|---|---|---|
| Speech | Moving, the texts broadly agree | Microphone, the more accurate | `texts agree` |
| No speech | Moving | Lips | `no speech` |
| Speech | Still, face in view | Neither: someone else is talking | `mouth still` |
| Speech | Face not in view | Microphone, as with Voice | `face not in view` |
| Speech | Moving, the texts clearly disagree | Microphone when the mouth's movement follows the sound, else lips | `texts disagree, …` |

Two more cases follow from these. Speech beside a mouth that moves too little for a phrase comes from the microphone (`mouth moving`). So does speech for which the lips gave no text (`nothing read from the lips`).

The log has one line per phrase with its source, reason and length, never its text.

## Phrases

- A phrase is what the lip-reading service calls one: it ends after the mouth rests. Words the microphone heard outside any of them form phrases of their own, separated by 0.6 s without a word.
- When speaking turns into mouthing within one movement of the mouth, or the reverse, the phrase is ended there (`end_phrase` with `at`, see the [service protocol](lipread-service-protocol.md)). It takes a second of mouthing without a word.
- The live text shows the lips' preview until the microphone's words are there, then the source the rules choose so far. The text sent is the decided one. Phrases from the lips are punctuated; the microphone's already are.
- After sending, a phrase that no text from the lips can change is not waited for.

## When one side fails

| Failure | The recording |
|---|---|
| Camera denied or missing, model missing, service stopped | Goes on with the microphone alone. The status says why, once. |
| No microphone, or it stops | Goes on with the lips alone. The status says so, once. |
| Both | Ends with a message; nothing is sent. |

## Thresholds

All are in `PhraseArbiter.Threshold`.

| Threshold | Value | Why |
|---|---|---|
| The texts agree | 0.35 of their words in common, in order | Of 19 phrases, 17 had 0.39 or more in common with their own sound. The other two were John's Spanish and Greek, which the model cannot read. Against someone else's sound the most was 0.26. |
| Movement follows the sound | correlation of 0.2 | See below. |
| A still mouth | moving in at most 15% of the frames | While speaking, 4% or fewer of the one-second windows were that still. |
| Mouthing | moving in at least 60% of the frames for 1 s without a word | No phrase of the six clips was cut in a pause. |

## Measured

On six people talking to a camera for about 45 s each, from [the clips of the anchor test](../../spikes/lipread-runtime/ANCHORS.md), with Phonon 2 and the installed lip-reading model. Mouthing is the picture without its sound, someone else is the sound of another clip, and a still mouth is the calmest 0.4 s of each clip as a loop.

| Case | Result |
|---|---|
| Speaking | 678 of 678 words from the microphone; no phrase from the lips |
| Mouthing | every phrase from the lips |
| Someone else talks, lips still | left out in 36 of 36 pairs |
| Speaking, face not in view | every word from the microphone |
| Mouthing while someone else talks | 83 of 95 phrases from the lips (87%); the other 12 took the other person's words |
| Speaking, but the lips are misread completely | 16 of 19 phrases from the microphone (84%) |
| The sound stops or begins half way through a phrase | the change found within 0.2 s in 31 of 38 (82%), elsewhere in 1 |

**The movement rule is the weak one.** It only decides when the texts disagree. It gets 84% of a person's own and 89% of someone else's sound right over 16 s, 76% and 71% over 4 s, and 67% and 64% over 2 s. Other features, a time shift between the two and a fitted model did no better across speakers. So a short phrase mouthed while someone else talks can still take the other person's words.

**Time from sending to the text**, in real time on an M4 with 24 GB, six captures of 4 to 8 s each: 0.37 s on average with Voice (0.25 to 0.55) and 0.47 s with Both (0.27 to 0.79), so about 0.1 s more while speaking. One capture each of mouthing, of mouthing under another voice and of speaking that turned into mouthing took 0.69 to 0.77 s, because the lips' last text is read after sending.

**Memory:**

| | Voice | Both |
|---|---|---|
| Lip-reading service, highest | none | 2.3 GB |
| Lip-reading service after a capture | none | 1.5 GB, for five minutes, then none |
| The app's process in the test, highest | 0.38 GB, while it loads the speech model | 0.40 GB |

A Mac with 8 GB can hold that beside macOS, but not much more, so Both is offered there with a note in Settings. This was not tried on such a Mac.

## Not covered

- No one has used it live yet: the clips are people speaking, not people mouthing, listening or smiling. A listener who smiles or chews may count as moving; then the movement rule decides.
- A listener is read as still from footage of a calm mouth, not from someone who really listens.
- The clips are of one speaker each. With two faces in view the service reads one of them.

## Measuring again

`BothRecordedSpeechTests` runs the rules on `tests/fixtures/both-speech`, the measurements (numbers and words, no picture or sound) of the two public domain clips. `BothRecordingTests` makes such files and runs whole captures with the real models:

```bash
# A folder with <name>.mp4 at 25 fps and <name>.wav at 16 kHz, mono, starting together
export RELAY_BOTH_CLIPS=/path/to/clips RELAY_RUST_BIN_DIR=/path/to/release
RELAY_BOTH_SPEECH_DIR=/path/to/out swift test --filter BothRecordingTests/testRecord   # RELAY_BOTH_CLIP=<name> for one
RELAY_BOTH_SPEECH_DIR=/path/to/out swift test --filter BothRecordedSpeechTests
RELAY_BOTH_LIVE=1 swift test --filter BothRecordingTests/testLive                      # needs address and william
```

Check that sound and picture really start together: cutting the Ogg source of `address` by its time stamps put them 4.16 s apart.
