#!/usr/bin/env python3
"""Time the Python engine on the fixture clips the way main.rs times the Rust runtimes.

    uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt \
        rust/relay-lipread-proto/bench_python.py [--half] [--runs N]

The Speechless app runs the encoder on MPS in FP32; --half tries FP16. The decoder runs on
six CPU threads.
"""
import argparse
import json
import os
import statistics
import sys
import time
from pathlib import Path

os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
CACHE = Path.home() / "Library/Caches/relay-runner/lipread-reference"
sys.path.insert(0, str(CACHE / "speechless/Engine"))
import torch  # noqa: E402
from safetensors.torch import load_file  # noqa: E402

import flare  # noqa: E402
from fast_beam import decode  # noqa: E402


@torch.inference_mode()
def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model-dir", type=Path, default=Path(
        os.getenv("RELAY_LIPREAD_MODEL_DIR") or
        Path.home() / "Library/Application Support/relay-runner/models/lipread"))
    parser.add_argument("--half", action="store_true")
    parser.add_argument("--runs", type=int, default=5)
    args = parser.parse_args()

    def timed(run):
        start = time.perf_counter()
        result = run()
        return time.perf_counter() - start, result

    start = time.perf_counter()
    torch.set_num_threads(6)
    reader = flare.load(args.model_dir, device="cpu")
    dtype = torch.float16 if args.half else torch.float32
    reader.encoder.to("mps", dtype=dtype)

    def encode(lip, face):
        return reader.encoder(lip.to("mps", dtype), face.to("mps", dtype)).cpu().float()

    warm = torch.zeros(1, 1, 50, 88, 88)
    decode(reader, encode(warm, warm), lambda: False, beam=1)
    print(f"python{' fp16' if args.half else ''}: loaded and warm in {time.perf_counter() - start:.2f} s")
    for case in json.loads((CACHE / "fixtures/index.json").read_text())["cases"]:
        if not case["name"].startswith("clip"):
            continue
        data = load_file(CACHE / f"fixtures/{case['name']}.safetensors")
        encodes = [timed(lambda: encode(data["lip"], data["face"])) for _ in range(args.runs + 1)]
        enc = encodes[-1][1]
        decodes = [timed(lambda: decode(reader, enc, lambda: False, beam=10)) for _ in range(args.runs)]
        difference = (enc - data["encoder"]).abs()
        first, e = encodes[0][0], statistics.median(t for t, _ in encodes[1:])
        d = statistics.median(t for t, _ in decodes)
        same = "identical" if decodes[-1][1] == case["beam10"]["text"] else "DIFFERS"
        print(f"{case['name']:14} encode {e:.3f} s (first {first:.3f})  decode {d:.3f} s  total {e + d:.3f} s  "
              f"encoder max {difference.max():.5f} mean {difference.mean():.6f}  text {same}", flush=True)


if __name__ == "__main__":
    main()
