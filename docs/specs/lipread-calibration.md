# Lip calibration

**Status:** The engine (RR-664), its screen and row in Settings (RR-665), and its step in onboarding (RR-666). To try the engine from Terminal, see [Trying lip calibration on your own lips](../lip-calibration-test.md).

The lip-reading model has never seen the user's face, and it learned from people speaking aloud. Calibration records sentences the user is asked to mouth, trains a small personal adapter on them on this Mac, and uses the adapter only when it reads sentences it was not trained on better than the standard model does. How long training takes, how much memory it needs and how its gradients were checked is in [`spikes/lipread-runtime/CALIBRATION.md`](../../spikes/lipread-runtime/CALIBRATION.md).

All of it is in `relay-lipread`. `tests/contract/test_lipread_calibration.py` checks this document.

| Command | What it does |
| --- | --- |
| `sentences` | Prints the [sentences](#the-sentences) as JSON. |
| `record --socket <path>` | Records them, from the app's camera frames. Needs no model. |
| `train` | Trains an adapter, tests it, and keeps it if it is better. |
| `calibration` | Prints what is recorded and which reader is in use, as JSON. |
| `delete-calibration` | Deletes everything calibration has kept. |
| `compare` | Prints a table of how well 6, 12 and 20 sentences do. A test tool; the app does not use it. |

`--calibration-dir <dir>` names the [folder](#storage), by default `RELAY_LIPREAD_CALIBRATION_DIR`, then `~/Library/Application Support/relay-runner/lip-calibration`. `serve` takes it too. `train`, `calibration` and `compare` take `--model-dir` as `serve` does. A wrong command line exits 2.

## The sentences

`relay-lipread sentences` prints an array of `{"text", "test"}` in the order to show them: 20 to train on and 8 with `"test": true` to test with, spread over the list. They are in `rust/relay-lipread/src/sentences.rs`. A test sentence is never trained on. That holds for its text: if a practice take has the text of a test sentence, training leaves it out.

## Recording

```bash
relay-lipread record --socket <path> [--calibration-dir <dir>]
```

The process, its socket, its one connection, its exit statuses and its messages are those of [`serve`](lipread-service-protocol.md): the same 5-byte header, the same [frames](lipread-service-protocol.md#frame) with the same face values, JSON requests in and JSON events out, one per line. It loads no model, so it works while the model is still downloading. It has no test mode, because there is nothing to replace.

| `op` | Effect |
| --- | --- |
| `sentence` | Asks for a take of `text`, a string. `test` is the sentence's `test`. `id` is a whole number from 0 that the client chooses; events repeat it. Replaces a sentence that was asked for before. |
| `discard` | Deletes the newest take kept on this connection, and at the next `discard` the one before. Answered with `discarded`. To record the last sentence again, send `discard` and then `sentence`. |
| `shutdown` | Ends the process. No answer. |

| `event` | Fields | Meaning |
| --- | --- | --- |
| `ready` | `protocol` (`1`), `pid`, `takes` | Sent once, at once. `takes` is what was recorded before, oldest first, each with `take` (its number), `text` and `test`. |
| `face` | `found`, `active`, `motion`; with a face also `x`, `y`, `size`, `turn`, `tilt` | A frame was handled; at most 30 a second. Sent with and without a sentence. `active`: the user is mouthing the sentence. The rest is [the head](#the-head). |
| `take` | `usable`, then `take` and `frames`, or `reason` | The sentence was mouthed, or cannot be. |
| `discarded` | `take` | The number of the take that was deleted, or `0` when there was none left. |
| `error` | `code`, `message` | `save_failed` and `discard_failed`: the disk refused. The others are those of `serve`: `invalid_request`, `invalid_frame`, `unknown_op`, `unknown_message`, `message_too_large`. |

Every event has `id`: the sentence that is wanted, or `0`.

After `sentence` there is nothing to press. The mouthing begins with the first movement, by the [phrase rules](lipread-pipeline.md#4-phrase-detection-capture) live reading uses, and ends when the mouth has rested for 0.98 s. Then `take` follows:

- **`usable: true`**: the take is stored. Nothing is recorded until the next `sentence`.
- **`usable: false`**: nothing is stored, and the same sentence is still wanted. Show the reason and let the user go on.

| `reason` | When |
| --- | --- |
| `no_face` | No face for 3 s while waiting for the mouthing. Said again every 3 s. |
| `face_lost` | The face, or the frames, went away before the mouth came to rest, or for more than 0.25 s in between. |
| `hardly_moved` | The mouth moved for less than 0.18 s, or not at all in 10 s with a face in view. |
| `too_short` | The mouthing took less than 0.15 s for each word, so part of the sentence is missing. |
| `too_long` | The take is longer than 12 s. The user was probably talking. |
| `too_dark` | The face's mean brightness is below 30 of 255; without a face, the whole frame's is below 20. |

### The head

For the person the screen draws (RR-665). As seen in the unmirrored frame, from the same anchors as the crops, not smoothed:

| Field | Meaning |
| --- | --- |
| `x`, `y` | The middle of the face, from 0 at the left and the top to 1 |
| `size` | The distance between the eyes, relative to the width of the frame |
| `turn` | Degrees, positive with the nose towards the right of the frame |
| `tilt` | Degrees, positive when turned clockwise |

`turn` is estimated from how far the nose is from the middle between the eyes. On five of the clips in [`ANCHORS.md`](../../spikes/lipread-runtime/ANCHORS.md) it was 2.9 degrees from Apple Vision's own yaw on average, and `tilt` 2 degrees from its roll. Nodding is not estimated.

## Training and the test

```bash
relay-lipread train [--model-dir <dir>] [--calibration-dir <dir>]
```

It says how it goes on standard output, one JSON object per line. Notes of MLX or macOS go to stderr.

| `event` | Fields | Meaning |
| --- | --- | --- |
| `started` | `protocol` (`1`), `pid`, `test_mode`, `practice`, `test` | How many takes it trains on and tests with. |
| `progress` | `stage`, `done` | `done` goes from 0 to 1 over the whole run. `stage` is `standard` (testing the standard model), `training`, or `personal` (testing the adapter). |
| `result` | `in_use`, `words`, `standard`, `personal`, `seconds`, `peak_memory_bytes` | The end. `in_use` is `personal` or `standard`. `standard` and `personal` each have `errors`, the words read wrong of `words`, and `rate`, the word error rate from 0. |
| `stopped` | `reason` | `request`: a signal came or the parent process has gone. `live_reading`: `serve` was started and needs the model. |
| `error` | `code`, `message` | `not_enough_sentences`: fewer than 6 practice or 8 test sentences. `model_unavailable`, `model_in_use` (by `serve`), `already_training`, or `training_failed`. |

| Exit status | When |
| --- | --- |
| 0 | After `result`, whichever reader is in use |
| 1 | After `error` |
| 3 | After `stopped` |

- **From the standard model, every time**, on every practice take there is, also those of earlier rounds. An adapter is never trained further.
- **What is trained**: a low-rank change (rank 8) to the attention, feed-forward and convolution projections of the encoder's 18 conformer layers, 4.6 million numbers. Ten epochs, and more with few sentences so that there are at least 50 steps. The rest of the encoder and the decoder stay as they are.
- **The test**: every test take is read by the standard model and by the model with the adapter, both as `serve` loads them and at the beam it uses for final texts. Word errors are the insertions, deletions and replacements against the sentence. The adapter is kept when it makes **at least two fewer word errors**. Otherwise the standard model is in use from then on, also when an adapter was in use before.
- **The training settings** are fixed. They were chosen on recordings of another speaker than the one the result was measured on, and nothing in training looks at the test sentences.
- **Stopping**: send `SIGTERM`. It ends within a moment, whatever the model is doing, and leaves the adapter and scores from before in place. The outcome is stored in one step at the very end.
- **Priority**: it runs at nice 10. The app must run it as a process of its own.
- **Not while lips are read**: training and `serve` never hold the model at the same time. `train` answers `model_in_use` while `serve` runs, which the app keeps up for five minutes after the last recording, so stop it first or, as the app does, ask again later. If `serve` starts while training runs, training stops within a sentence and `serve` loads its model after that. They agree through `flock` on the model's files.

## Which reader is in use

`serve` looks for an adapter when it loads the model. It uses the one there is when its SHA-256 is right, it was made for the encoder that is installed (by SHA-256) and it fits its layers. `ready` then has `personal: true`. Anything else means the standard model and, when there should have been an adapter, a line on stderr; it is never a reason not to start. Without an adapter nothing `serve` says or reads is different. To have a new adapter used, start `serve` again.

`relay-lipread calibration` prints one object:

```json
{"in_use": "personal", "words": 60, "standard": {"errors": 20, "rate": 0.33}, "personal": {"errors": 14, "rate": 0.23},
 "takes": [{"take": 1, "text": "please open the file i was working on", "test": false}]}
```

`in_use` is decided as `serve` would now, so it can be `standard` although the last test was won. `words`, `standard` and `personal` are the last test's and are missing before the first.

## Storage

In `~/Library/Application Support/relay-runner/lip-calibration`, a folder only the user can open (mode 0700, files 0600):

| File | Contents |
| --- | --- |
| `000001.take`, … | A line of JSON (`text`, `test`, `frames`), then for each frame at 25 fps the lip crop and the face crop, 96×96 grey bytes each. About 0.5 MB for a second. |
| `adapter-<digest>.safetensors` | The adapter in use, 18 MB |
| `calibration.json` | The scores of the last test and which reader is in use; with an adapter its file, its SHA-256 and that of the encoder it was made for |

- No camera frame and no sound is stored, and what the models read is not either.
- The crops stay until they are deleted, so that a later round trains on everything recorded so far.
- No command puts the text of a sentence on stderr. Only `sentences`, `calibration` and the `ready` of `record` give it to the caller.
- A file gets its name only when it is whole. `delete-calibration` also removes what a killed process left half written, and the folder. It refuses while a training runs.

## In the app

Settings > Transcription > TrueWhisper has the row **Lip calibration**, which opens the calibration screen in place of the page. [Onboarding](#in-onboarding) offers it too. `LipCalibration` runs the commands above, `LipCalibrationRecorder` records, and `LipCalibrationScreen` is the view, in Settings and in onboarding. How they look is in [`docs/design/lip-calibration`](../design/lip-calibration/README.md).

- **How many sentences** there are comes from `relay-lipread sentences`, and nowhere else.
- **A round** is every sentence once. The sentence shown is the first that was recorded least often, so stopping, a relaunch and **Calibrate again** need nothing stored besides the takes. **Redo last sentence** reaches back to when the screen was opened, as `discard` does.
- **The camera** and `record` run from when the screen comes into view until it leaves it. Nothing is recorded before **Start**.
- **Training starts by itself** when a round is complete and the model is installed: after the last sentence, after the model's download, and at the next launch. Without a calibration folder nothing runs at launch.
- **Lip reading comes first.** The app never stops `serve` to train. On `model_in_use`, `already_training` and `stopped` it asks again every 30 seconds, and Settings says that it waits.
- **Removing the model** ends a training and keeps the recordings, the scores and the adapter. The training starts over when the model is back.
- **Deleting** ends a training, then runs `delete-calibration`. If the personal reader was in use, `serve` is stopped, so that the next recording loads the standard one.
- **The notch** says "Your personal lip reader is on" once, when a training has put one in use. During onboarding that waits until onboarding is finished. Any other result shows only in Settings.

The drawn person is `AgentPersonBody` in `Sources/RelayAgentOrb`: the agent orb's renderer with other lobes. It follows [the head](#the-head) mirrored, eased and within limits, and dims in the middle when there has been no face for 0.3 s. With Reduce Motion it does not breathe or drift.

### In onboarding

The step comes straight after the camera step, for someone who chose **Use TrueWhisper** and allowed the camera. **Not now**, a camera that is not allowed, **Skip** on the camera step and an app without `relay-lipread` leave it out.

- **Calibrate** shows the calibration screen. **Skip**, **Finish later** at any sentence and **Continue** after the last one all lead to the coding agent choice at once. Nothing after it waits for the lip-reading model, which downloads in the setup step, or for the training.
- **The step is saved** as `lipCalibration`, so a relaunch returns to it. It then says how many sentences are recorded and offers to **Carry on**, or that all are recorded and offers **Continue**. If the camera is no longer allowed, onboarding goes on.
- **Running onboarding again** shows the calibration there is with its result, and offers **Calibrate again**. A Mac that finished onboarding on an earlier version is not sent back to the step.

## Test mode

`RELAY_LIPREAD_TEST_MODE=1` replaces the model in `train` and `compare`, as it does in [`serve`](lipread-service-protocol.md#test-mode), and nothing else: takes, scores, the adapter's file and its checks, the locks, stopping and the messages are real. `started` then has `test_mode: true`, `result` has no `peak_memory_bytes`, and `ready` of `serve` in test mode says whether an adapter would be used.

| Variable | Default | Meaning |
| --- | --- | --- |
| `RELAY_LIPREAD_TEST_TRAIN_MS` | `0` | How long training takes |
| `RELAY_LIPREAD_TEST_STANDARD_ERRORS` | `6` | The word errors of the standard model |
| `RELAY_LIPREAD_TEST_PERSONAL_ERRORS` | `2` | The word errors with the adapter. `5` gives an adapter that is not kept. |
| `RELAY_LIPREAD_CALIBRATION_DIR`, `RELAY_LIPREAD_MODEL_DIR` | see above | Other folders than the user's |

```bash
(cd rust && cargo build --locked -p relay-lipread)
python3 -m unittest discover -s tests/contract -p 'test_lipread_calibration.py'
```
