#!/usr/bin/env python3
"""The lip-reading reference (RR-653): converted model files and fixtures from Python.

Run with uv from the repository root:

    uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt \
        scripts/lipread/reference.py model
    uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt \
        scripts/lipread/reference.py fixtures

`model` fetches Speechless and the FLARE checkpoint at their pinned revisions, converts
the checkpoint, checks every digest and installs the model directory. `fixtures` runs the
Python engine and writes what the Rust port is compared against. Nothing is written inside
the repository. See docs/specs/lipread-pipeline.md.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
CACHE = HOME / "Library/Caches/relay-runner/lipread-reference"
MODEL_DIR = HOME / "Library/Application Support/relay-runner/models/lipread"

SPEECHLESS_URL = "https://github.com/andytyler/speechless"
SPEECHLESS_COMMIT = "4daee8985574f964437d9e2fedc8a8fbed4e52a6"
CHECKPOINT_URL = ("https://huggingface.co/Anony94/FLARE-checkpoints/resolve/"
                  "4274a85d71186eda7ac425e13e0de27596b3265a/"
                  "exp_22_2_large/finetuned/checkpoints/checkpoint_last.pt")
CHECKPOINT_BYTES = 4_847_720_701
CHECKPOINT_SHA256 = "ceaaf364ab47cda05dddc05dc109752cede57c989d7f9481b765e29e227cbf25"

# The first five digests are also pinned by Speechless in script/flare.sha256.
MODEL_FILES = {
    "encoder.safetensors": "d21732f1f63a4cd118e3de31b2e6b42563e75cb92f3ec6e5a26711e68b190728",
    "decoder.safetensors": "4210821511027777e797fc2123da04b68d7df90975fa4fcd80fe753c8c83ab49",
    "manifest.json": "648da9841941200385da293e6c037d8498ca59ffaaafce7004fd824ef511779a",
    "english.onnx": "dd922d459da618cd324280889740608b76fb3e9e61d3f402291be1251f91421b",
    "english.model": "9e86d0263de80b3b68327a21f5350c8cdf846e4c4400253c9baf05e3d44871c3",
    "dict.wrd.txt": "aa0e4c431a21162c1c89f79416209a05219546afb63b6847ea3a26bce155ba4e",
}

# A US government work in the public domain, hosted by Wikimedia Commons:
# https://commons.wikimedia.org/wiki/File:Weekly_Address_(2009-01-24),_small.ogv
CLIP_URL = "https://upload.wikimedia.org/wikipedia/commons/a/a5/Weekly_Address_%282009-01-24%29%2C_small.ogv"
CLIP_SHA256 = "adb86c11a0143a97ff7c582496a6cabbc809e96f1a9596db4765f03e244f81c6"
CLIP_SECONDS = {"clip-02s": (20.0, 2), "clip-04s": (24.0, 4), "clip-08s": (30.0, 8), "clip-16s": (40.0, 16)}

SEED = 653
SYNTHETIC_FRAMES = (50, 100, 200, 400)
# Any legal prefix will do: it starts with EOS, as the search does.
PREFIX = [2, 10, 57, 301, 4, 820, 33, 129]

SENTENCES = [
    "hello",
    "where are you going tonight",
    "what time is it in new york",
    "can you send the report to sarah",
    "my name is john smith and i live in london",
    "i'm not sure that's what she meant",
    "don't forget to call your mother",
    "we have 3 meetings on monday and 2 on friday",
    "the year was 1984 and it was cold",
    "is this the right place",
    "yes",
    "no i can't do that",
    "please open the window it's hot in here",
    "how much does it cost",
    "she said they'd arrive at 10",
    "barack obama was born in hawaii",
    "the united states of america",
    "who wrote pride and prejudice",
    "let's meet at the coffee shop on king street",
    "i think we should wait until tuesday",
    "could you turn the volume down",
    "thank you very much",
    "he works at the bbc in manchester",
    "i went to paris london and rome last summer",
    "why didn't you tell me",
    "if it rains we'll stay at home",
    "read the first 20 pages of the book",
    "okay so what do you want to do now",
    "you’re late again",
    "good morning everyone welcome to the show",
    "it takes about 45 minutes by train",
    "the doctor said that i should drink more water",
    "microsoft and apple are based in the usa",
    # Over the 256-token limit: returned unchanged.
    " ".join(["this sentence is far too long for the punctuation model"] * 30),
]


def sha256(path: Path) -> str:
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def check(path: Path, expected: str) -> None:
    if (actual := sha256(path)) != expected:
        raise SystemExit(f"{path.name}: SHA-256 is {actual}, expected {expected}")


def download(url: str, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--proto", "=https",
                    "--retry", "5", "--continue-at", "-", "--output", str(path), url], check=True)


def speechless(cache: Path) -> Path:
    """The Speechless source at the pinned commit."""
    repo = cache / "speechless"
    if not (repo / ".git").exists():
        subprocess.run(["git", "init", "--quiet", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "fetch", "--quiet", "--depth", "1", SPEECHLESS_URL,
                        SPEECHLESS_COMMIT], check=True)
    subprocess.run(["git", "-C", str(repo), "checkout", "--quiet", "--force", SPEECHLESS_COMMIT], check=True)
    return repo


def model(args) -> None:
    repo = speechless(args.cache)
    checkpoint = args.cache / "checkpoint_last.pt"
    if not checkpoint.exists() or checkpoint.stat().st_size < CHECKPOINT_BYTES:
        print(f"Downloading the FLARE Large checkpoint ({CHECKPOINT_BYTES:,} bytes)", flush=True)
        download(CHECKPOINT_URL, checkpoint)
    check(checkpoint, CHECKPOINT_SHA256)
    print("Checkpoint verified", flush=True)

    # convert_flare.py checks the checkpoint again, converts it, downloads the punctuation
    # files (and Speechless's face landmarker) and checks all of them against flare.sha256.
    converted = args.cache / "converted"
    shutil.rmtree(converted, ignore_errors=True)
    subprocess.run([sys.executable, str(repo / "script/convert_flare.py"), "--source", str(checkpoint),
                    "--out", str(converted)], check=True)
    shutil.copyfile(repo / "Engine/flare/dict.wrd.txt", converted / "dict.wrd.txt")

    args.model_dir.mkdir(parents=True, exist_ok=True)
    for name, digest in MODEL_FILES.items():
        check(converted / name, digest)
        staged = args.model_dir / f".{name}.partial"
        shutil.copyfile(converted / name, staged)
        staged.replace(args.model_dir / name)
        print(f"{digest}  {name}")
    print(f"Installed in {args.model_dir}")


def clip_frames(path: Path, start: float, seconds: int):
    """BGR frames resampled to 25 fps by nearest capture time, as live.py's frames25 does."""
    import cv2
    video = cv2.VideoCapture(str(path))
    fps = video.get(cv2.CAP_PROP_FPS)
    for _ in range(round(start * fps)):  # seeking is not frame-exact in Ogg
        video.grab()
    frames = []
    while len(frames) < round((seconds + 0.1) * fps):
        ok, frame = video.read()
        if not ok:
            raise SystemExit("The clip ended early")
        frames.append(frame)
    return [frames[round(i / 25 * fps)] for i in range(seconds * 25)]


def crops(frames, landmarks: Path, preprocess: dict):
    """Lip and face crops of consecutive 25 fps frames, T×96×96 uint8 each."""
    import cv2
    import flcrops
    from flanchors import anchors, interpolate
    from flface import FaceTracker
    tracker = FaceTracker(landmarks)
    marks = []
    for i, frame in enumerate(frames):
        found = tracker.detect(frame, i * 40)
        marks.append(None if found is None else anchors(found))
    tracker.close()
    missing = sum(m is None for m in marks)
    if missing:
        print(f"  no face in {missing} of {len(marks)} frames (interpolated)")
    marks = interpolate(marks)
    gray = [cv2.cvtColor(f, cv2.COLOR_BGR2GRAY) for f in frames]
    params = flcrops.CropParams.from_dict(preprocess)
    return flcrops.lip_crops(gray, marks, params), flcrops.face_crops(gray, marks, params)


def fixtures(args) -> None:
    repo = speechless(args.cache)
    sys.path.insert(0, str(repo / "Engine"))
    os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
    import numpy as np
    import torch
    from safetensors.torch import save_file

    import flare
    from fast_beam import decode
    from flare.encoder import frames_to_tensor
    from punctuation import Punctuator

    for name, digest in MODEL_FILES.items():
        check(args.model_dir / name, digest)
    out = args.out or args.cache / "fixtures"
    out.mkdir(parents=True, exist_ok=True)
    torch.set_num_threads(6)
    # FP32 on the CPU is the reference. The Speechless app runs the same FP32 weights on MPS.
    reader = flare.load(args.model_dir, device="cpu")

    # Synthetic: blurred noise that drifts, so neighbouring frames are related.
    inputs = {}
    rng = np.random.default_rng(SEED)
    for n in SYNTHETIC_FRAMES:
        base = rng.integers(0, 256, (2, n // 5 + 2, 12, 12)).astype(np.float32)
        streams = torch.nn.functional.interpolate(torch.from_numpy(base)[:, None], size=(n, 96, 96),
                                                  mode="trilinear", align_corners=True)[:, 0]
        inputs[f"synthetic-{n:03d}"] = tuple(streams.round().to(torch.uint8).numpy())

    clip = args.cache / "clip.ogv"
    if not clip.exists():
        download(CLIP_URL, clip)
    check(clip, CLIP_SHA256)
    for name, (start, seconds) in CLIP_SECONDS.items():
        inputs[name] = crops(clip_frames(clip, start, seconds), args.cache / "converted/landmarks.task",
                             reader.preprocess)

    index = {"speechless": SPEECHLESS_COMMIT, "checkpoint_sha256": CHECKPOINT_SHA256, "seed": SEED,
             "prefix": PREFIX, "clip": {"url": CLIP_URL, "sha256": CLIP_SHA256, "licence": "public domain"},
             "cases": []}
    for name, (lip, face) in inputs.items():
        with torch.inference_mode():
            lip_t, face_t = (frames_to_tensor(x, "cpu", torch.float32) for x in (lip, face))
            enc = reader.encoder(lip_t, face_t)
            scores = reader.decoder(torch.tensor([PREFIX]), enc)
        case = {"name": name, "frames": len(lip)}
        for beam in (4, 10):
            tokens, text = beam_tokens(decode, reader, enc, beam)
            case[f"beam{beam}"] = {"tokens": tokens, "text": text}
        save_file({"lip": lip_t.contiguous(), "face": face_t.contiguous(), "encoder": enc.contiguous().clone(),
                   "prefix_logprobs": scores.contiguous().clone()}, str(out / f"{name}.safetensors"))
        index["cases"].append(case)
        print(f"{name}: {case['beam10']['text']!r}", flush=True)
    write_json(out / "index.json", index)

    formatter = Punctuator(args.model_dir)
    write_json(out / "punctuation.json", [
        {"text": s, "ids": formatter.tokenizer.encode(s.replace("’", "'").lower(), add_bos=True, add_eos=True),
         "formatted": formatter.format(s)} for s in SENTENCES])
    print(f"Fixtures written to {out}")


def beam_tokens(decode, reader, enc, beam: int):
    """fast_beam.decode returns only text; keep the ids it passes to detokenise."""
    import fast_beam
    original, seen = fast_beam.detokenise, []
    fast_beam.detokenise = lambda ids, symbols: seen.append(list(ids)) or original(ids, symbols)
    try:
        text = decode(reader, enc, lambda: False, beam=beam)
    finally:
        fast_beam.detokenise = original
    return seen[-1], text


def write_json(path: Path, value) -> None:
    path.write_text(json.dumps(value, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    for run in (model, fixtures):
        command = commands.add_parser(run.__name__)
        command.set_defaults(run=run)
        command.add_argument("--cache", type=Path, default=CACHE)
        command.add_argument("--model-dir", type=Path,
                             default=Path(os.getenv("RELAY_LIPREAD_MODEL_DIR") or MODEL_DIR))
    command.add_argument("--out", type=Path, help="fixture folder (default: <cache>/fixtures)")
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
