# Lip-reading service protocol

**Status:** Implemented (RR-656, punctuation RR-660). The app's client is `LipReadingClient` and `LipReadingProcess` in `Sources/relay-runner/STT` (RR-658), for voice input from the lips alone and from both the microphone and the lips (RR-663).

`relay-lipread serve` turns camera frames into text. The app sends each frame with the face anchors it found; the service cuts the crops, finds phrases, and answers with live previews and final texts. It also punctuates a finished text on request. What happens to a frame on the way is in [the pipeline note](lipread-pipeline.md). This document describes the process and its socket, as checked by `tests/contract/test_lipread_contract.py`, which starts the service as an opaque command in its [test mode](#test-mode).

Frames, crops and text stay in memory. `serve` writes no files, opens no network connection, and never puts text or image data in its diagnostics.

## Process

```bash
relay-lipread serve --socket <path> [--model-dir <dir>] [--calibration-dir <dir>]
```

- `--socket` is the Unix stream socket to listen on. A leftover file at that path is replaced, and the socket is readable and writable by its owner only.
- `--model-dir` defaults to `RELAY_LIPREAD_MODEL_DIR`, then `~/Library/Application Support/relay-runner/models/lipread`.
- `--calibration-dir` is where a [personal adapter](lipread-calibration.md#which-reader-is-in-use) may be. Without one the standard model reads.
- The service listens at once and loads the model meanwhile. That takes from under a second to many seconds, because macOS sometimes has to compile the model's shaders again. `ready` reports the end of it. Frames and requests sent before `ready` are handled normally, except that no text comes before it.
- It accepts **one** connection for its whole life, then closes the listening socket and removes its path.
- stderr carries diagnostics. stdout is unused.

| Exit status | When |
| --- | --- |
| 0 | After `shutdown`, when the client closes the connection, when the parent process exits, and on `SIGTERM` or `SIGINT`. Phrases without a final text and `format` requests without an answer are dropped. |
| 1 | It cannot listen, the model cannot be loaded, the reader failed, or the client sent a message over the limit. Except when it cannot listen, an `error` event says why. |
| 2 | The command line is wrong. |

### Environment

| Variable | Default | Meaning |
| --- | --- | --- |
| `RELAY_LIPREAD_MODEL_DIR` | see above | The model directory. |
| `RELAY_LIPREAD_CALIBRATION_DIR` | `~/Library/Application Support/relay-runner/lip-calibration` | Where a personal adapter may be. |
| `RELAY_LIPREAD_TEST_MODE` | unset | `1` selects the [test mode](#test-mode). |
| `RELAY_LIPREAD_TEST_LOAD_MS` | `0` | Test mode only: how long loading takes. |
| `RELAY_LIPREAD_TEST_DECODE_MS` | `0` | Test mode only: how long reading a phrase or a preview takes. |

## Client to service

Binary messages, because frames are large. All numbers are little-endian:

| Bytes | Type | Meaning |
| --- | --- | --- |
| 0–3 | `u32` | Length of the payload, at most 16 MiB (16,777,216) |
| 4 | `u8` | `0` a request, `1` a frame |
| 5… | | The payload |

### Frame

A 64-byte header, then the pixels:

| Bytes | Type | Meaning |
| --- | --- | --- |
| 0–7 | `u64` | Capture time in microseconds, from any clock |
| 8–11 | `u32` | Width in pixels |
| 12–15 | `u32` | Height in pixels |
| 16–19 | `u32` | `1` when a face was found, else `0`. The other bits are reserved and must be 0. |
| 20–51 | 8 × `f32` | `x` and `y` of the right eye, left eye, nose base and mouth |
| 52–55 | `f32` | Lip opening |
| 56–59 | `f32` | Mouth width |
| 60–63 | `f32` | Eye distance |
| 64… | `u8` | Width × height luma pixels, row by row from the top, without padding |

- The face values are those of `FaceAnchors`, described under [Frames from the app](lipread-pipeline.md#frames-from-the-app): pixels of this frame, unmirrored, not smoothed. They are ignored when no face was found.
- Send every frame, also those without a face: phrases end when the face has been gone for a while.
- Luma is full range, 0 black to 255 white, as the reference computes it: `0.299 R + 0.587 G + 0.114 B`. A video-range plane (16 to 235) has to be stretched first.
- A frame that is not later than the one before is ignored. After `reset` any time is accepted, so send `reset` when the clock changes.

### Requests

A JSON object with `op`. Unknown fields are ignored.

| `op` | Effect |
| --- | --- |
| `end_phrase` | Ends the phrase in progress, with every frame sent so far. Answered at once with `boundary`; the final text follows. With `at`, a capture time in microseconds, the phrase ends at that time instead, and its frames since then go on as the next phrase; `boundary` names the one that ended. An `at` outside the phrase in progress changes nothing. |
| `finish_now` | The same, but its final text is read faster (beam 4 instead of 10). Answered with `boundary` when every phrase has its final text, so what came before it is all there is. |
| `reset` | Drops the phrase in progress and every phrase that has no final text yet. Answered with `reset`, after which nothing more is said about them; a `finish_now` that was not answered yet gets no `boundary`. |
| `format` | Punctuates and capitalises `text`, a string. Answered with `formatted`, which repeats `id`, a whole number from 0 that the client chooses. See [Punctuation](#punctuation). |
| `warm_punctuation` | Loads the punctuation model, so that the next `format` need not wait for it. No answer. |
| `release_punctuation` | Unloads the punctuation model. The next `format` or `warm_punctuation` loads it again. No answer. |
| `shutdown` | Ends the service. No answer. |

After `end_phrase` without `at`, `finish_now` and `reset`, a new phrase needs new mouth movement.

### Punctuation

The lip-reading model writes lowercase text without punctuation. `format` turns `where are all of the unicorns` into `Where are all of the unicorns?`, with a model of its own: `english.onnx` and `english.model` in the model directory, as described in [the pipeline note](lipread-pipeline.md#10-punctuation-punctuationpy). It is meant for a finished text, which may join several phrases.

- Only capitals and one `.`, `,` or `?` after a word are ever added. Words that have a capital or a digit already keep their spelling.
- The text comes back as it was when it is over 4,096 characters or 256 tokens, when a word is not plain (letters and digits, with single apostrophes between them, and one space between words), or when the model would change anything else.
- It also does when the two files are not installed or the model fails. There is no `error` event; a failure is noted on stderr, without the text.
- The model is loaded by the first `format` or `warm_punctuation`, on a thread of its own. These requests are done in the order they came, and never hold up frames, previews or finals. They work before `ready` too, and `reset` does not affect them.
- The loaded model takes about 190 MB. macOS 27 keeps freed memory in the process for later use, so after `release_punctuation` the service's footprint stays where it was. To have the memory returned at once, start the service with `MallocLargeCache=0` in its environment.

## Service to client

UTF-8 JSON objects, one per line. Every event has `event` and `id`. Except in `formatted`, `id` is the number of the phrase the event is about, or `0` when it is about none. Phrases count from 1 for the life of the process, also across `reset`.

| `event` | Fields | Meaning |
| --- | --- | --- |
| `ready` | `protocol` (`1`), `pid`, `test_mode` | The model is loaded. Sent once. With a personal adapter in use it also has `personal: true`. |
| `face` | `found`, `active`, `motion`, `start` | A frame was handled; at most 30 a second. `found`: it had a face. `active`: a phrase is in progress, `id` is its number and `start` is there. `motion`: how much the mouth moved in the last 0.19 s, as a share of the eye distance; a phrase starts above 0.032. One with `found: false` also follows `end_phrase`, `finish_now` and `reset`. |
| `partial` | `text`, `start`, `end` | A preview of the phrase in progress, replacing the one before. Sent only when it differs. |
| `pending` | `text`, `start`, `end` | The phrase has ended. `text` is its last preview, or empty. |
| `final` | `text` | The phrase's text, lowercase and without punctuation as the model writes it. Empty when nothing was said. |
| `boundary` | `op` | The answer to `end_phrase` or `finish_now`, which `op` repeats. `id` is the newest phrase, ended by this request or before; after an `at` inside a phrase, the phrase that ended there. |
| `reset` | | The answer to `reset`. `id` is the newest phrase dropped or finished; later ones are new. |
| `formatted` | `text` | The answer to `format`: its text punctuated, or as it was. `id` is the request's. |
| `error` | `code`, `message` | See [Errors](#errors). |

`start` and `end` are the capture times, in microseconds, of the first and the last frame of the phrase that were read. A phrase starts up to 0.48 s before the mouth moved.

A phrase always goes `partial`\*, `pending`, `final`, unless `reset` cuts it off. Phrases normally get their finals in order, but one that needs no reading (nothing was said, or too many are waiting) gets its final at once, so join texts by `id`.

### Errors

| `code` | Meaning | Then |
| --- | --- | --- |
| `model_unavailable` | The model is missing, incomplete or cannot be loaded. `message` names the file. | Exits 1 |
| `internal_error` | The model's thread stopped. | Exits 1 |
| `message_too_large` | A message claims to be over 16 MiB. The next message cannot be found. | Exits 1 |
| `decode_failed` | The phrase `id` could not be read. Its `final` follows, with the last preview as its text. | Goes on |
| `invalid_frame` | The pixels do not match the width and height, or a face value is not a number or beyond ±100,000. | Skips the message |
| `invalid_request` | The payload is not a JSON object with an `op`, or a `format` has no usable `id` and `text`. | Skips the message |
| `unknown_op`, `unknown_message` | An `op` or message type the service does not know. | Skips the message |

A preview that cannot be read is only noted on stderr.

## Scheduling

- One thread takes frames and finds phrases, another runs the model, a third [punctuates](#punctuation). Reading a preview or a final never holds up frames.
- The encoder cannot be interrupted, so a final may wait for the preview being encoded: up to 0.7 s for the longest phrase, and longer while other apps keep the GPU busy.
- A phrase is offered for a preview every 0.46 s, once it has 10 frames and 0.76 s. Only the newest offer is kept. A preview is dropped when its phrase ends.
- Finals go before previews, in the order the phrases ended. Three can wait while one is read; a phrase that ends then gets its last preview as its final text. `finish_now` always gets its phrase read.
- While [training](lipread-calibration.md#training-and-the-test) holds the model, the model is loaded once training has stopped, which `serve` makes it do. That adds up to a few seconds before `ready`.
- Nothing runs on a timer. If frames stop coming, the phrase in progress stays open until the next frame or request.

## Test mode

`RELAY_LIPREAD_TEST_MODE=1` replaces the models and nothing else: no weights are needed, and every preview and final reads

```text
frames <F> lip <L> face <A> beam <B>
```

with the number of frames at 25 a second, the mean pixel value of the lip and face crops, and the beam. `ready` then has `test_mode: true`.

Every `formatted` reads

```text
load <N> text <the request's text>
```

where the punctuation model has been loaded `N` times: more than once only after `release_punctuation`.

## Differences from Speechless

The service ports `Engine/live.py` and `Engine/flcrops.py` of Speechless at the commit in [the pipeline note](lipread-pipeline.md#pinned-sources). It differs in these ways:

- Speechless takes JPEGs on stdin and finds landmarks itself.
- `boundary` answers `finish_now` only after the finals of earlier phrases too. Speechless answers after the last phrase alone.
- Speechless reads a preview and a final at the same time, taking turns at the encoder. Here one thread does both. A final still waits no longer: at most for the encoder to finish with a preview, which then stops at its next token.
- `face` has the detector's own measure as `motion`. Speechless sends an animation level for its overlay instead, with the head's position (`x`, `y`), which needs landmarks the app does not send.
- An unusable message is reported and skipped, where Speechless stops.
- The punctuation model is not loaded at the start, only for the first request that needs it.
- An unusable `format` is reported, where Speechless ignores it.
- There is no "Practice" mode.

## Running the suite

```bash
(cd rust && cargo build --locked -p relay-lipread)
python3 -m unittest discover -s tests/contract -p 'test_lipread_contract*.py'
```

| Variable | Default | Meaning |
| --- | --- | --- |
| `RELAY_LIPREAD_SERVICE_CMD` | `rust/target/debug/relay-lipread` (the folder is `RELAY_RUST_BIN_DIR` when set) | The service under test, split like a shell command line |
| `RELAY_LIPREAD_CONTRACT_WAIT_SECONDS` | `10` | How long a case waits for something the service should do promptly |

The suite skips when the binary is not built.
