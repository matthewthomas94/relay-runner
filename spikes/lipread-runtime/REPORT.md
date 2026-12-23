# Which runtime runs FLARE Large from Rust (RR-653)

Date: 2026-12-23. Hardware: MacBook Pro (Mac16,1), Apple M4, 24 GB, macOS 27.3. Prototype: [`rust/relay-lipread-proto`](../../rust/relay-lipread-proto). What the model does and how to rebuild the fixtures: [`docs/specs/lipread-pipeline.md`](../../docs/specs/lipread-pipeline.md).

## Result

**Use Apple MLX through `mlx-rs` 0.34.0, for both the encoder and the decoder, in FP16 on the GPU.** It decodes a 4 s phrase in 0.20 s, about three times faster than the Python engine on the same machine in the same hour, with the same text on every fixture. It uses the least memory of everything tried (2.1 GB) and loads the model in 0.2 s.

Its cost is the build: it compiles Apple's C++ library with CMake, downloads that source during the build, and ships one extra 1.5 MB file. [What RR-654 must know](#what-rr-654-must-know) lists what to do about that.

If that cost turns out to be unacceptable, ONNX Runtime on the CPU also meets the target (4 s in 0.55 s, identical text), and the app already links it. It needs different, larger model files, nearly twice the memory, and six CPU threads for every preview.

## Measurements

Seconds for encode + decode at beam 10, on the four real clips. Each figure is the mean of two rounds, and each round is the median of several runs after the first. Every runtime ran the same clips, one process at a time, in turn.

| Runtime | 2 s | 4 s | 8 s | 16 s | Load and warm | Peak memory |
|---|---|---|---|---|---|---|
| **MLX, FP16, GPU** | 0.08 + 0.04 = **0.12** | 0.14 + 0.06 = **0.20** | 0.28 + 0.11 = **0.39** | 0.55 + 0.42 = **0.97** | 0.2 s | 2.1 GB |
| MLX, FP32, GPU (one round) | 0.11 + 0.12 = 0.23 | 0.21 + 0.16 = 0.37 | 0.41 + 0.29 = 0.69 | 0.78 + 0.68 = 1.45 | 0.3 s | 3.6 GB |
| ONNX Runtime, FP32, CPU | 0.22 + 0.08 = 0.30 | 0.43 + 0.12 = 0.55 | 0.91 + 0.29 = 1.20 | 1.76 + 0.75 = 2.52 | 1.8 s | 3.9 GB |
| candle, FP16, GPU | 0.26 + 0.11 = 0.36 | 0.56 + 0.24 = 0.79 | 1.18 + 0.63 = 1.81 | 2.35 + 2.43 = 4.78 | 0.7 s | 3.3 to 3.6 GB |
| Python engine today, FP32, MPS and CPU | 0.19 + 0.16 = 0.36 | 0.36 + 0.22 = 0.58 | 0.67 + 0.42 = 1.09 | 1.18 + 1.15 = 2.33 | 4.7 s | not measured |
| Python engine, the ticket's figures | 0.21 | 0.43 | 0.85 | 1.46 | 3.5 s | 2.4 GB + 2.8 GB on the GPU |

Core ML, through ONNX Runtime's execution provider, was measured on the 4 s clip only, with the decoder on the CPU:

| Core ML encoder | 4 s | First preparation of one clip length | Reopening it | Disk per length |
|---|---|---|---|---|
| CPU and GPU | 0.18 to 0.22 + 0.13 = 0.32 to 0.34 | 65 s | 4 s | about 3 GB |
| CPU and Neural Engine | 0.62 to 0.69 + 0.18 = 0.81 to 0.86 | 94 s | 27 s | not measured |
| One graph for any length, GPU | fails: macOS cannot build the execution plan (error −14) | | | |

### Agreement with the reference

The reference is the Python engine in FP32 on the CPU. The encoder's output has a standard deviation of about 0.5 and a largest value of about 8 on the clips.

| Runtime | Encoder, largest difference | Encoder, mean difference | Decoder log-probabilities, largest difference | Tokens at beam 4 and 10 |
|---|---|---|---|---|
| MLX FP16 | 0.0121 | 0.0005 | 0.0109 | identical, 10 of 10 |
| MLX FP32 | 0.00001 | under 0.000001 | 0.00001 | identical, 8 of 8 |
| candle FP16 | 0.0106 | 0.0004 | 0.0131 | identical, 8 of 8 |
| ONNX Runtime CPU | 0.00001 | under 0.000001 | 0.00001 | identical, 8 of 8 |
| Core ML, GPU or Neural Engine setting | 0.00001 | under 0.000001 | (CPU decoder) | identical, 4 s clip |

The eight cases are all the fixtures. MLX FP16 was also run on synthetic inputs of 5 and 490 frames, the shortest that reaches the model and the longest it accepts.

### Build and shipping

All build with the pinned Rust 1.94.1 and `--locked`. Binary sizes are for the whole prototype with only that runtime.

| Runtime | Binary | Also ships | Build needs | Licences |
|---|---|---|---|---|
| MLX (`mlx-rs` 0.34.0, MLX 0.32.2) | 15.9 MB | `mlx.metallib`, 1.5 MB with `metal-jit`, 184 MB without | CMake, Metal toolchain, network access during the build; 8 min 48 s from clean | MIT or Apache 2.0 crates; bundled MLX, fmt, nlohmann/json and gguflib MIT or MIT-style, metal-cpp Apache 2.0 |
| candle 0.11.1 | 3.5 MB | nothing | nothing extra | all on the `scripts/rust-licenses` allow list |
| ONNX Runtime (`ort` 2.0.0-rc.15) | 27.8 MB, already in the app through `relay-speech` | nothing | nothing new | as today; `webpki-root-certs` (CDLA-Permissive-2.0) is build-only |

The MLX build time is at background priority with other work running, so expect less from a normal shell.

## What was rejected

- **candle.** It works, and has the simplest build, but it is slower than the Python engine on everything over 2 s. It has no 3D convolution and runs a depthwise convolution as one convolution per channel, so the prototype replaces the first with matrix products and the second with a Metal kernel of its own. Its fused attention does not support the decoder's 192-wide heads. The prototype was not tuned further, so a faster candle version may be possible.
- **Core ML.** Fast once prepared, but it needs a separate graph for each clip length, and phrases can be any length up to 490 frames. Each length costs a minute and about 3 GB of disk. Rounding lengths up to a few sizes would need a masked model, which is no longer the reference. With the Neural Engine setting, the results agree to FP32 precision and are slower than plain CPU, which suggests the Neural Engine, an FP16 device, was hardly used; that was not confirmed.
- **ONNX Runtime on the CPU.** Exact and good enough, so it is the fallback. Against it: the encoder must be exported to a 1.3 GB FP32 file, which would replace the hosted model files; and a 16 s phrase takes 2.5 s of six threads, while previews run about twice a second.
- **burn.** Not built, assessed from its published source only. Version 0.21.0 has 3D convolution and attention on its GPU backend. From 0.22 on, its releases need Rust 1.95, above our pinned 1.94.1, so choosing it means an old release or a toolchain change, with MLX already qualifying.

## Parity tolerance for the production crate

Against the FP32 fixtures, with MLX in FP16:

- Tokens and text identical at beam 4 and beam 10 on every fixture. This is the real test.
- Encoder output: largest absolute difference at most 0.03, mean at most 0.001.
- Decoder log-probabilities for the fixed prefix, from the reference encoder output: largest absolute difference at most 0.03.

The limits are about two to three times what was measured. When a check fails, run the same code in FP32, which should agree to 0.0001; that separates a port error from rounding.

## What RR-654 must know

1. **Use the `metal-jit` feature.** The shader file shrinks from 184 MB to 1.5 MB at the same speed. The price is the first launch of a newly installed copy, which compiles shaders for 5.8 s; later launches take 0.2 s. Run a silent warm-up at install or first enable, not on the user's first phrase.
2. **Set `MACOSX_DEPLOYMENT_TARGET=14.0`.** Otherwise MLX targets the build machine's own macOS, and the app supports macOS 14. The measured MLX build used 14.0; running it on macOS 14 itself is untested.
3. **That setting breaks proc macros with Xcode 27.2.** `cargo build --release` fails with "can't find crate for `num_enum_derive`", because stripping damages the build-time libraries (dyld: "mis-aligned LINKEDIT string pool"). `strip = "none"` under `[profile.release.build-override]`, or `CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none`, fixes it.
4. **Provide CMake.** This Mac has none; the prototype used the `cmake` 3.31.6 wheel from PyPI. The release workflow runs on `macos-15` with Xcode 16, where the MLX build has not been tried.
5. **Pin the C++ sources.** `Cargo.lock` does not cover them. The build script fetches MLX by the tag `v0.32.2` (commit `1f8e74e3f12f31365464a6867c6579f0e9b29d85` when built here), fmt by tag, and nlohmann/json and metal-cpp by URL without a checksum. A release build should use vendored or verified copies. `scripts/rust-licenses` does not see them either, so `THIRD_PARTY_NOTICES.md` needs them by hand, along with the notices for the ported model code.
6. **Place the shader file.** MLX looks beside the executable, then at the build machine's path. Without the file it fails with a clear error. In the app it belongs in `Contents/Resources`, set with `mlx_rs::metal::set_metallib_path` (this call was not exercised). The build writes the file to `~/.mlx` unless `MLX_RS_METAL_PATH` is set.
7. **Signing is fine.** An ad-hoc signature with the hardened runtime and no entitlements runs.
8. **Limit the buffer cache.** MLX keeps freed GPU buffers without limit: 4.9 GB at the peak, against 2.1 GB with `memory::set_cache_limit(256 MB)`. A 1 GB limit used 2.8 GB and decoded 16 s slightly faster.
9. **Keep all MLX work on one thread.** Its arrays cannot move between threads. Load the model, encode and decode on one worker thread, and pass plain `Vec<f32>` in and out.
10. **Cancellation.** Encoding is a single call of up to 0.7 s for 490 frames. Decoding can stop between tokens.
11. **The Speechless app runs its encoder in FP32**, not FP16: `flare.load(device="cpu")` widens the weights before they move to MPS. FP16 is our choice, and the fixtures show it is safe.

## How it was measured

- **Clips.** Four stretches of a public-domain weekly address (URL and digest in the pipeline note), cropped by the Python pipeline: 2, 4, 8 and 16 s. Synthetic noise makes the model repeat a phrase, so it is used for agreement, not speed.
- **Times** start with normalised pixels in memory and end with token ids. Face tracking is excluded. "Load and warm" covers reading the weights and one 2 s inference, with the files already in the disk cache. Preparing Core ML and MLX's first launch are the cold figures given above.
- **Memory** is the process's lifetime peak footprint (`proc_pid_rusage`), which includes GPU buffers, over a run that ends with the 16 s clip.
- **Priority.** Orchestrator workers run at background priority on the efficiency cores, which made CPU work about five times slower. As in RR-479, the figures come from a temporary `launchctl submit` job at normal priority, which was removed afterwards.
- **The machine was in use.** Load averages were 3.5 to 5, and the desktop itself kept the GPU 30 to 97% busy before the runs. The two rounds differ by up to 20%. This may also be why the Python engine measured slower than in the ticket, though its clips were different too. Compare rows of the first table with each other, not with the ticket's row.

## Repeating it

```sh
# Model and fixtures: see docs/specs/lipread-pipeline.md. Then, from the repository root:
UV="uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt"
eval "$UV rust/relay-lipread-proto/bench_python.py"
eval "$UV --with onnx==1.17.0 rust/relay-lipread-proto/export_onnx.py"   # 6.8 GB, for ONNX Runtime only

cd rust/relay-lipread-proto   # the MLX build needs cmake on PATH
export CARGO_TARGET_DIR="$TMPDIR/lipread-target" MLX_RS_METAL_PATH="$TMPDIR/lipread-metallib"
MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none \
    cargo run --release --locked --features mlx,mlx-rs/metal-jit -- mlx mlx
cargo run --release --locked --features candle -- candle candle --cases clip
cargo run --release --locked --features onnx -- onnx-cpu onnx-cpu --cases clip
```

The command exits with an error if any decoded token differs from the reference.
