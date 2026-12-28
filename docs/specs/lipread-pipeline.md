# Lip-reading pipeline

The reference for Relay Runner's open-vocabulary lip reading: what the Python engine does from camera frame to text, with its constants, so the Rust port (RR-653 to RR-662) can be written and checked without the Python source. The runtime choice is in [`spikes/lipread-runtime/REPORT.md`](../../spikes/lipread-runtime/REPORT.md).

Steps 7 to 9 are ported in `rust/relay-lipread` (RR-654), in FP16 on MLX. `relay-lipread decode --input <case>.safetensors [--model-dir <dir>] [--beam N]` runs them on one fixture and prints the text, tokens and times as JSON. macOS can drop MLX's compiled shaders between runs, not only after an install, so loading takes from under a second to many seconds; `Model::warm_up` pays that before the first phrase.

Steps 2 to 6 are ported in the same crate as a service (RR-656): `relay-lipread serve` takes frames with their anchors and answers with text, as [`lipread-service-protocol.md`](lipread-service-protocol.md) describes. The app bundle ships the binary (RR-657), without the model, and starts it for TrueWhisper (RR-658).

The same binary trains and uses a personal adapter for the encoder (RR-664): [Lip calibration](lipread-calibration.md).

## Pinned sources

| What | Where | Pin | Licence |
|---|---|---|---|
| Speechless (engine and conversion script) | `https://github.com/andytyler/speechless` | commit `4daee8985574f964437d9e2fedc8a8fbed4e52a6` | MIT |
| FLARE Large | `https://huggingface.co/Anony94/FLARE-checkpoints`, `exp_22_2_large/finetuned/checkpoints/checkpoint_last.pt` | revision `4274a85d71186eda7ac425e13e0de27596b3265a`, 4,847,720,701 bytes, SHA-256 `ceaaf364ab47cda05dddc05dc109752cede57c989d7f9481b765e29e227cbf25` | MIT |
| Punctuation model | `https://huggingface.co/1-800-BAD-CODE/punctuation_fullstop_truecase_english` | revision `b26fd1c40e88678859048898218ea4edcc24c84a` | Apache 2.0 |
| Real test clip | [Weekly Address (2009-01-24)](https://commons.wikimedia.org/wiki/File:Weekly_Address_(2009-01-24),_small.ogv), Wikimedia Commons | SHA-256 `adb86c11a0143a97ff7c582496a6cabbc809e96f1a9596db4765f03e244f81c6` | Public domain (US government work) |

FLARE is described in arXiv 2610.19559; its code is `https://github.com/jxzhanggg/FLARE` (MIT). Part of its training video (LRS2, AVYT-talking) was licensed for non-commercial research.

Notices to keep with ported code: the crops, anchors, tracker wrapper and small decoder come from Ghostwriter (`Engine/LICENSE.Ghostwriter`, MIT); the encoder from FLARE (`LICENSE.FLARE`, MIT), its frontend from ConvNeXt (`LICENSE.ConvNeXt`, MIT) and its conformer layers from Hugging Face Transformers' Qwen2, Llama and Mistral code (`LICENSE.Transformers`, Apache 2.0); everything else from Speechless (`LICENSE`, MIT).

## Reproducing the model and the fixtures

Needs macOS on Apple silicon, [uv](https://docs.astral.sh/uv/), git, curl and about 12 GB of free disk. From the repository root:

```bash
REF="uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt scripts/lipread/reference.py"
eval "$REF model"      # fetch, verify, convert, install
eval "$REF fixtures"   # run the Python engine and write the fixtures
```

`model` fetches Speechless at its commit, downloads the checkpoint (resuming a partial download), checks its SHA-256, converts it with Speechless's `script/convert_flare.py`, which also fetches the punctuation files and checks everything against `script/flare.sha256`, then checks each file again and installs it. The model directory is `--model-dir`, else `RELAY_LIPREAD_MODEL_DIR`, else `~/Library/Application Support/relay-runner/models/lipread`. The app does not use this script: it downloads the converted files, pinned in `LipReadingModel` (`Sources/relay-runner/Onboarding/VoiceModelDownload.swift`), when the user chooses voice input that reads the lips (RR-659):

| File | Bytes | SHA-256 |
|---|---|---|
| `encoder.safetensors` (FP16, 636 tensors) | 686,293,816 | `d21732f1f63a4cd118e3de31b2e6b42563e75cb92f3ec6e5a26711e68b190728` |
| `decoder.safetensors` (FP16, 159 tensors) | 114,976,376 | `4210821511027777e797fc2123da04b68d7df90975fa4fcd80fe753c8c83ab49` |
| `manifest.json` | 1,030 | `648da9841941200385da293e6c037d8498ca59ffaaafce7004fd824ef511779a` |
| `dict.wrd.txt` | 9,801 | `aa0e4c431a21162c1c89f79416209a05219546afb63b6847ea3a26bce155ba4e` |
| `english.onnx` (upstream `punct_cap_seg_en.onnx`) | 209,532,928 | `dd922d459da618cd324280889740608b76fb3e9e61d3f402291be1251f91421b` |
| `english.model` (upstream `spe_32k_lc_en.model`) | 587,902 | `9e86d0263de80b3b68327a21f5350c8cdf846e4c4400253c9baf05e3d44871c3` |

`fixtures` writes to `~/Library/Caches/relay-runner/lipread-reference/fixtures` (`--cache` and `--out` change it):

- `<case>.safetensors` for `synthetic-050`, `-100`, `-200`, `-400` (seeded blurred noise) and `clip-02s`, `-04s`, `-08s`, `-16s` (the clip above, cropped by the Python pipeline): `lip` and `face` (`1×1×T×88×88`, normalised), `encoder` (`1×T×768`) and `prefix_logprobs` (`1×8×1000`, the decoder's log-probabilities for the prefix in `index.json`). All are FP32, computed on the CPU.
- `index.json`: the pins, the token prefix, and each case's beam-search tokens and text at beam 4 and beam 10.
- `punctuation.json`: for 34 sentences, the token ids with BOS and EOS, and the formatted text.

`reference.py live` writes to `lipread-reference/live` in the same folder. It needs `model` and then `scripts/lipread/anchors.py`, whose clips and Vision anchors it feeds to Speechless's own `Capture`: four stretches of three clips, with uneven frame times and dropped frames. Each case has `<case>.frames` (the luma frames sent, one after the other), `<case>.crops` (the lip and face crops of each phrase at 25 fps) and an entry in `index.json` with the frame times, face values and texts. `cargo test --release --locked -p relay-lipread --test live -- --nocapture` compares the service with them.

The cache also holds the checkpoint, the Speechless source and the clip. Deleting the folder is safe; nothing in it is committed.

## Frames from the app

The app replaces step 1 below and the landmark averaging in step 2. It finds the face with Apple Vision, whose anchors are close enough to MediaPipe's that the model reads as well with either ([`ANCHORS.md`](../../spikes/lipread-runtime/ANCHORS.md)), so the Rust service needs no landmark model. For each camera frame the service should expect:

| Field | Meaning |
|---|---|
| Capture time | seconds, strictly increasing |
| Image | the unmirrored frame; only its grayscale is used |
| `rightEye`, `leftEye`, `noseBase`, `mouth` | the four anchors of step 2, `x` and `y` each. `rightEye` is the subject's, on the image left |
| `lipOpening` | distance between the middles of the inner lips (13 to 14 in step 4) |
| `mouthWidth` | distance between the mouth corners (61 to 291) |
| `eyeDistance` | distance between the outer eye corners (33 to 263) |

- All positions and distances are pixels of the image sent, as fractional numbers, with the origin at the top left. If the image is scaled down, scale them with it.
- The seven landmark values come from `FaceAnchors` in `Sources/TrueWhisper` and are all present or all absent. A frame without a face is still sent, without them, because phrase detection counts the time without a face.
- `FaceAnchors` has already applied the correction to the mouth anchor. The service must not correct again.
- The anchors are not smoothed. Smoothing (step 2), motion and phrase detection (step 4, with the same thresholds) belong to the service.

[`lipread-service-protocol.md`](lipread-service-protocol.md#frame) defines how they are encoded.

## From frame to text

### 1. Capture and landmarks (`live.py`, `flface.py`)

Frames arrive as JPEGs with a capture time. MediaPipe FaceLandmarker (`float16/1`, video mode, one face, detection and tracking confidence 0.5) returns 478 points, scaled to pixels. Its timestamps must strictly increase.

### 2. Anchors (`flanchors.py`)

Each frame is reduced to four points, each the mean of a set of landmarks:

| Anchor | Landmark indices |
|---|---|
| Right eye (left in an unmirrored image) | 33 133 144 145 153 154 155 157 158 159 160 161 163 173 246 7 |
| Left eye | 263 362 373 374 380 381 382 384 385 386 387 388 390 398 466 249 |
| Nose base | 97 98 2 326 327 |
| Mouth | 0 13 14 17 37 39 40 61 78 80 81 82 84 87 88 91 95 146 178 181 185 191 267 269 270 291 308 310 311 312 314 317 318 321 324 375 402 405 409 415 |

The anchors are averaged over a centred window of up to 13 frames: at frame `i` of `n`, `m = min(6, i, n − 1 − i)` frames on each side. The average is then moved so that the mean of its four points equals that of the frame's own anchors, which keeps the head's position but smooths its shape.

### 3. Crops (`flcrops.py`, `Capture.aligned` in `live.py`)

The frame is converted to grayscale. A similarity transform (rotation, uniform scale, translation; OpenCV `estimateAffinePartial2D` with LMEDS) maps the smoothed anchors to these points on a 256×256 canvas, and `warpAffine` (bilinear, black outside) draws it:

`(102.074, 94.272) (156.361, 93.578) (129.004, 135.903) (129.313, 157.823)`

- **Lip crop**: 96×96 pixels of the canvas around the transformed mouth anchor, its centre clamped to 48…208 and rounded half to even.
- **Face crop**: the whole canvas shrunk to 96×96 with area averaging.

Live, a crop is first made from the frame's own anchors for an immediate preview and replaced once enough later frames have arrived to smooth it. At the end of a phrase the last six frames get the shorter windows. The live engine does not fill in anchors for frames without a face, unlike `flanchors.interpolate`, which only the offline path uses: such frames get no crop, and step 5 repeats the crops around them.

### 4. Phrase detection (`Capture`)

Mouth motion is measured over the last 0.19 s (at least 3 samples): the larger of the range of lip opening (13 to 14) and 0.58 × the range of mouth width (61 to 291), both divided by the distance between the outer eye corners (33 to 263).

| Rule | Value |
|---|---|
| A phrase starts | motion above 0.032 for 2 frames in a row; the previous 0.48 s (at most 22 frames) is included |
| Motion continues | motion above 0.024 |
| A phrase ends | no face for 0.45 s, no motion for 0.98 s (1.45 s while weak), or 17.8 s long |
| Weak (discarded) | motion lasted under 0.18 s after the start, or fewer than 5 frames, or shorter than 0.28 s |
| Tail | frames later than 0.33 s after the last motion are dropped, keeping at least 10 |
| Gaps | after 0.35 s without a face, motion and smoothing restart; after 0.70 s without frames, the phrase is finished |
| Preview | every 0.46 s once the phrase is not weak and has 10 frames and 0.76 s |

### 5. 25 fps

Crops are resampled to 25 fps: for each time `first, first + 0.04, …` up to `last + 0.02`, the crop with the nearest capture time, at most 490 of them (19.6 s).

### 6. Input tensors

The centre 88×88 of each 96×96 crop, `(x / 255 − 0.421) / 0.165`, as `1×1×T×88×88` for each of the lip and face streams.

### 7. Encoder (`flare/encoder.py`, `convnext.py`, `conformer.py`)

About 343M parameters. All convolutions, linears and norms have biases unless noted.

**Frontend**, one per stream (`feature_extractor_video_face`, `feature_extractor_video_lip`), 96 channels out of the first layer:

1. 3D convolution 1→96, kernel (5, 4, 4), stride (1, 4, 4), padding (2, 0, 0), no bias; LayerNorm over channels, eps 1e-6. Gives `T×96×22×22`. This is the only layer that looks at neighbouring frames, two on each side.
2. ConvNeXt on every frame: four stages of two blocks with widths 96, 192, 384, 768 and depthwise kernels 7, 7, 5, 3 (same-size padding). A block is depthwise convolution, LayerNorm (eps 1e-6), linear ×4, exact (erf) GELU, linear back, times a learned per-channel `gamma`, plus the input. Before stages 2 to 4: LayerNorm (eps 1e-6), then a 2×2 convolution with stride 2, with padding 1 only before stage 3. Sizes are 22, 11, 6, 3.
3. Mean over the 3×3 positions, LayerNorm (eps 1e-6), linear 768→768.

**Fusion**: concatenate `[zeros (the absent audio stream), face, lip]` to 2304 values, LayerNorm (eps 1e-5), linear to 768.

**Conformer**, 18 layers, every norm an RMSNorm with eps 1e-6 computed in FP32:

1. `x + 0.5 · mlp1(norm1(x))`; the MLP is `down(silu(gate(x)) · up(x))`, 768→3072→768, no biases.
2. `x + attention(norm2(x))`: 12 query heads and 2 key/value heads of width 64, each key/value head shared by 6 consecutive query heads. Rotary positions on queries and keys, theta 1e6, in the "rotate half" layout (the first 32 values pair with the last 32). Softmax in FP32, no mask, output projection without bias.
3. `x + conv(x)`: RMSNorm, linear 768→1536, GLU (first half times the sigmoid of the second), depthwise 1D convolution with kernel 15 and padding 7, RMSNorm, SiLU, linear 768→768.
4. `x + 0.5 · mlp2(norm3(x))`, then a final RMSNorm.

There is no norm after the last layer. Output: `1×T×768`.

Speechless loads the FP16 file into FP32 and runs the encoder on MPS in FP32, falling back to the CPU on an error or a non-finite output. On MPS it pads the clip into blocks of 64 frames plus 2 on each side for the frontend, to avoid one Metal graph per length; the result is mathematically the same.

### 8. Decoder (`flare/small_decoder.py`)

About 57M parameters: 6 pre-norm Transformer layers of width 768 with 4 heads of 192, ReLU feed-forward of 3072, LayerNorms with eps 1e-5, a final LayerNorm, and an output layer tied to the token embedding. Cross-attention reads the encoder output directly.

Tokens (1000): BOS 0, PAD 1, EOS 2, UNK 3, then the 996 lines of `dict.wrd.txt` in order (the text before the last space). The embedding is not scaled. The token at index `i` (from 0) gets the sinusoidal position `p = i + 2`: `sin(p · f_j)` for `j` in 0…383, then `cos(p · f_j)`, with `f_j = exp(−j · ln(10000) / 383)`.

### 9. Search (`fast_beam.py`)

Incremental beam search with cached self-attention keys and values, on the CPU with 6 threads. It starts from EOS with score 0 and runs at most `min(110, floor(T / 3) + 8)` steps. At each step:

1. Log-softmax in FP32; BOS, PAD and UNK are forbidden, and at the last step everything but EOS.
2. Take the `2 × beam` best sums of path score and log-probability.
3. In that order, a candidate ending in EOS is finished with score `sum / step`; any other becomes a beam, until there are `beam` of them.
4. Stop when at least `beam` hypotheses have finished in total, or no beam is left.

The answer is the finished hypothesis with the best score, the first one on a tie. Text is the tokens' pieces joined, with `▁` as a space, trimmed. Previews and quick finishes use beam 4, a phrase's final text beam 10.

### 10. Punctuation (`punctuation.py`)

An ONNX model on the CPU with 2 threads. Text is returned unchanged unless it is at most 4,096 characters and every space-separated word matches `[a-zA-Z0-9]+(?:['’][a-zA-Z0-9]+)*`.

1. Replace `’` with `'`, lowercase, encode with sentencepiece (`english.model`), add BOS and EOS. Over 256 ids, return the text unchanged.
2. Run `english.onnx` with `input_ids` (`1×N`, int64). The second output is a mark class per token, the third a capital flag per character (the first 16 of a piece).
3. For each token between BOS and EOS, uppercase the flagged characters and append the mark: classes 0 to 4 are nothing, nothing (the acronym class, ignored), `.`, `,` and `?`. Join, turn `▁` into spaces, trim.
4. Keep the result only if the word count is unchanged and each word differs from the input only in case plus at most one trailing `.`, `,` or `?`. Case is applied only to words that were all lowercase and have no digit; the original apostrophe is kept. Anything else returns the input unchanged.

Ported in `rust/relay-lipread` (RR-660), with ONNX Runtime 1.31.0 and a sentencepiece search of its own that gives the reference's tokens. `relay-lipread format [--model-dir <dir>]` punctuates the lines on standard input, and `cargo test --release --locked -p relay-lipread --test punctuation -- --nocapture` checks tokens and texts against `punctuation.json`. The service offers it as [`format`](lipread-service-protocol.md#punctuation).
