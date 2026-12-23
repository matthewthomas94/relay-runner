#!/usr/bin/env python3
"""Compare Apple Vision's face anchors with MediaPipe's for lip reading (RR-655).

Run with uv from the repository root, after `reference.py model`. Needs ffmpeg and swiftc:

    uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt \
        scripts/lipread/anchors.py

Fetches the clips below, runs both trackers on the same 25 fps frames, and decodes each
phrase with crops cut from each set of anchors. Videos, anchors and results stay in
the cache; nothing is written inside the repository. The findings are in
spikes/lipread-runtime/ANCHORS.md.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from reference import CACHE, CLIP_SHA256, CLIP_URL, MODEL_DIR, check, download, speechless, write_json

REPO = Path(__file__).resolve().parents[2]
WIKI = "https://upload.wikimedia.org/wikipedia/commons/"
# name: URL, SHA-256, start and length in seconds of the part used, and the phrases in it:
# start and end in the original, and the words spoken (Whisper medium.en on the audio,
# split at pauses, numbers written out). Licences are in ANCHORS.md.
CLIPS = {
    "address": (CLIP_URL, CLIP_SHA256, 20, 50, [  # its sound starts 4.1 s after its picture; these are picture times
        (24.10, 32.72, "our economy could fall a trillion dollars short of its full capacity which translates into more than twelve thousand dollars in lost income for a family of four"),
        (33.42, 41.46, "and we could lose a generation of potential as more young americans are forced to forgo college dreams or the chance to train for the jobs of the future"),
        (42.58, 45.58, "in short if we do not act boldly and swiftly"),
        (46.06, 55.48, "a bad situation could become dramatically worse that is why i've proposed an american recovery and reinvestment plan to immediately jumpstart job creation"),
        (55.84, 62.64, "as well as long term economic growth i'm pleased to say that both parties in congress are already hard at work on this plan"),
        (63.14, 69.08, "and i hope to sign it into law in less than a month it's a plan that will save or create three to four million jobs"),
    ]),
    "sam": (WIKI + "4/48/WIKITONGUES-_Sam_speaking_English.webm",
            "fad57b91c051dbf389d238cdc42b9cd72aeb73a16e93afc9983b0a428ba91cf2", 5, 45, [
        (5.0, 10.1, "so much knowledge in one place and it's so easy to access"),
        (10.82, 14.08, "i don't need to read the big books go to the libraries"),
        (14.44, 17.08, "pay so much to access knowledge"),
        (17.44, 21.12, "i can just punch in the words and i get what i want"),
        (21.56, 24.06, "so that is what is amazing about wikipedia"),
        (24.36, 32.24, "it's what i love so much i've been able to get a lot of information about wikipedia and it's been amazing"),
        (32.52, 37.28, "i've been able to achieve a lot through the knowledge that i gained through wikipedia"),
        (38.04, 42.8, "and it's even more exciting when i learn that you can actually adjust wikipedia"),
        (44.34, 49.56, "the knowledge that's been added to wikipedia was contributed by people like you"),
    ]),
    "sandra": (WIKI + "7/7b/WIKITONGUES-_Sandra_speaking_English_and_Guyanese_Creole.webm",
               "0a85ff35fab52732f9d42717ef21c8d4c6a1941fb74a22c3263c4e674a8ca147", 0, 44, [
        (0.0, 6.42, "my name is sandra i came from guyana in nineteen ninety five"),
        (6.42, 11.44, "and when i was little i always wanted to come to america"),
        (12.48, 16.2, "and i came to america"),
        (16.94, 24.12, "and when we was little we always wanted to fly in a plane to come to america or go to a different country"),
        (24.12, 27.68, "and it came true it went true"),
        (28.0, 35.02, "and we were very poor in guyana our father died when i was two years old"),
        (35.42, 38.3, "we were six of us we grew with our grandparents"),
        (39.94, 42.82, "and that was it"),
    ]),
    "william": (WIKI + "4/4c/WIKITONGUES-_William_speaking_English.webm",
                "f0c58a97344e56f5470243b629e1a43e62746c1487991598ede2fbe129b15366", 5, 45, [
        (5.0, 7.68, "that's been written into law in twenty thirteen"),
        (21.46, 24.42, "you know that could range from your name to your date of birth"),
        (24.96, 33.38, "to your address and it categorizes these types of information from the least personal to the most personal"),
        (33.38, 38.5, "and it uses the concept of consent to make it more rigorous"),
        (38.81, 46.82, "in terms of how companies can actually ask for information from their consumers"),
        (48.0, 49.84, "it places certain information"),
    ]),
    "nigel": (WIKI + "d/d7/Nigel_Short_Interview_With_VOA_Persian.webm",
              "5460e63d9964f4b147d6ae9aecb79b924deede9e5e40541d681b7e9766dd58d7", 8, 45, [
        (8.0, 12.08, "i wouldn't like to predict what the general assembly will do"),
        (12.86, 20.28, "but if it is passed and the iranian chess federation doesn't alter its position"),
        (21.4, 25.48, "then it will be suspended"),
        (25.54, 34.66, "and it will be suspended for as long until we get some guarantees that this thing will not happen again"),
        (38.6, 41.22, "you know what we've got is"),
        (42.04, 45.44, "they don't answer questions directly"),
        (46.02, 52.98, "you know if you ask the federation do you permit the your players or do you"),
    ]),
    "john": (WIKI + "4/45/WIKITONGUES-_John_speaking_English%2C_Spanish%2C_and_Greek.webm",
             "d7e21292da737bb53045da9fe68cfab99bb68fee06748e859e8dbb6f31da1beb", 2, 45, [
        (2.0, 7.08, "my name is john and i wanted to share this video to speak in three different languages to you"),
        (7.64, 10.34, "all of which are native to myself and my family"),
        (12.62, 18.14, "i was born in the united states i was born and raised specifically in the dc metro area"),
        (18.14, 21.88, "but my father is from greece and my mother is from bolivia"),
    ]),
}
SOURCES = ("mediapipe", "vision_uncorrected", "vision", "mediapipe_nudged")
ANCHORS = ("right eye", "left eye", "nose base", "mouth")
NUDGE = 0.02  # of the eye distance


def frames(work: Path, cache: Path, name: str) -> Path:
    """The part of the clip used, as near-lossless 25 fps H.264 that both trackers can read."""
    url, digest, start, seconds, _ = CLIPS[name]
    source = cache / "clip.ogv" if name == "address" else work / f"{name}.webm"
    if not source.exists():
        download(url, source)
    check(source, digest)
    video = work / f"{name}.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(source), "-ss", str(start), "-t", str(seconds), "-an",
                    "-vf", "fps=25,scale=-2:'min(720,ih)'", "-c:v", "libx264", "-preset", "veryfast", "-crf", "6",
                    "-pix_fmt", "yuv420p", str(video)], check=True)
    return video


def mediapipe(video: Path, model: Path, out: Path) -> None:
    """MediaPipe's anchors and mouth measures for each frame, in vision-anchors.swift's format."""
    import cv2
    import numpy as np
    from flanchors import INNER_LIPS, MOUTH_CORNERS, anchors
    from flface import FaceTracker
    capture, tracker, result = cv2.VideoCapture(str(video)), FaceTracker(model), []
    while (read := capture.read())[0]:
        p = tracker.detect(read[1], len(result) * 40)
        result.append(None if p is None else {
            "anchors": anchors(p).tolist(),
            "opening": float(np.linalg.norm(p[INNER_LIPS[0]] - p[INNER_LIPS[1]])),
            "width": float(np.linalg.norm(p[MOUTH_CORNERS[0]] - p[MOUTH_CORNERS[1]])),
            "eyes": float(np.linalg.norm(p[33] - p[263])),
        })
    tracker.close()
    write_json(out, {"frames": result})


def track(work: Path, cache: Path, tool: Path, name: str) -> None:
    video = frames(work, cache, name)
    subprocess.run([str(tool), str(video), str(work / f"{name}.vision.json")], check=True, stderr=subprocess.DEVNULL)
    mediapipe(video, cache / "converted/landmarks.task", work / f"{name}.mediapipe.json")


def motion(marks):
    """live.py's mouth motion at each frame: samples of the last 0.19 s are 5 frames at 25 fps."""
    import numpy as np
    o, w = (np.array([m[k] / m["eyes"] for m in marks]) for k in ("opening", "width"))
    spans = [slice(max(0, i - 4), i + 1) for i in range(len(marks))]
    return np.array([max(np.ptp(o[s]), .58 * np.ptp(w[s])) if s.stop - s.start >= 3 else 0 for s in spans])


def distances(vision: dict, media: dict) -> tuple[dict, list]:
    """How far apart the anchors are, and Vision's uncorrected frames."""
    import numpy as np
    plain = []
    for f in vision["frames"]:
        a = f and np.array(f["anchors"])
        if f:
            dx, dy = a[1] - a[0]
            a[3] -= vision["mouthDrop"] * np.array([-dy, dx])
        plain.append(a if f else None)
    both = [i for i, (v, m) in enumerate(zip(vision["frames"], media["frames"], strict=True)) if v and m]
    v, m = [vision["frames"][i] for i in both], [media["frames"][i] for i in both]
    ref = np.array([x["anchors"] for x in m])
    eye = np.linalg.norm(ref[:, 1] - ref[:, 0], axis=1)
    out = {"frames": len(media["frames"]), "both": len(both), "eye_pixels": float(np.median(eye)),
           "no_face": {"vision": sum(x is None for x in vision["frames"]),
                       "mediapipe": sum(x is None for x in media["frames"])}}
    for key, a in (("vision_uncorrected", np.array([plain[i] for i in both])),
                   ("vision", np.array([x["anchors"] for x in v]))):
        off = np.linalg.norm(a - ref, axis=2) / eye[:, None]
        out[key] = {n: [float(np.median(off[:, k])), float(np.percentile(off[:, k], 95))] for k, n in enumerate(ANCHORS)}
        # Positive is right along the eye line and down the face.
        axis = (a[:, 1] - a[:, 0]) / np.linalg.norm(a[:, 1] - a[:, 0], axis=1)[:, None]
        down = np.stack([-axis[:, 1], axis[:, 0]], 1)
        out[key]["offset"] = {n: [float(np.mean(((ref - a)[:, k] * d).sum(1) / eye)) for d in (axis, down)]
                              for k, n in enumerate(ANCHORS)}
    a, b = motion(v), motion(m)
    out["motion"] = {"correlation": float(np.corrcoef(a, b)[0, 1]), "same_side_of_0.024": float(np.mean((a > .024) == (b > .024))),
                     "above_0.024": [float(np.mean(a > .024)), float(np.mean(b > .024))],
                     "median_when_still": float(np.median(a[b < .012])),
                     "eye_span_ratio": float(np.median([x["eyes"] / y["eyes"] for x, y in zip(v, m)]))}
    return out, plain


def edits(a: list[str], b: list[str]) -> int:
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]


def words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def decoded(name: str, work: Path, marks: dict, reader, preprocess) -> list[dict]:
    import cv2
    import numpy as np
    import torch
    import flcrops
    from fast_beam import decode
    from flanchors import interpolate
    capture, gray = cv2.VideoCapture(str(work / f"{name}.mp4")), []
    while (read := capture.read())[0]:
        gray.append(cv2.cvtColor(read[1], cv2.COLOR_BGR2GRAY))
    start, phrases = CLIPS[name][2], []
    for begin, end, spoken in CLIPS[name][4]:
        # A little lead-in and tail, as the phrase detector leaves.
        part = slice(max(0, round((begin - start - .2) * 25)), round((end - start + .3) * 25))
        phrase = {"start": begin, "end": end, "spoken": spoken}
        for source in SOURCES:
            a = interpolate([m if m is None else np.asarray(m, np.float32) for m in marks[source][part]])
            lip, face = flcrops.lip_crops(gray[part], a, preprocess), flcrops.face_crops(gray[part], a, preprocess)
            with torch.inference_mode():
                enc = reader.encode(lip, face).cpu()
                phrase[source] = decode(reader, enc, lambda: False, beam=10)
        phrases.append(phrase)
    return phrases


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--model-dir", type=Path, default=Path(os.getenv("RELAY_LIPREAD_MODEL_DIR") or MODEL_DIR))
    parser.add_argument("clips", nargs="*", help="only these clips (default: all)")
    parser.add_argument("--keep-tracks", action="store_true", help="reuse the frames and anchors of the last run")
    args = parser.parse_args()
    if unknown := set(args.clips) - set(CLIPS):
        parser.error(f"unknown clips: {', '.join(unknown)}")
    clips = args.clips or list(CLIPS)
    work = args.cache / "anchor-clips"
    work.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(speechless(args.cache) / "Engine"))
    os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
    import numpy as np
    import torch
    import flare
    import flcrops

    if not args.keep_tracks:
        tool = work / "vision-anchors"
        subprocess.run(["swiftc", "-O", "-suppress-warnings", "-parse-as-library", "-o", str(tool),
                        *(str(REPO / "Sources/TrueWhisper" / f) for f in ("LipGeometry.swift", "FaceAnchors.swift")),
                        str(REPO / "scripts/lipread/vision-anchors.swift")], check=True)
        with ThreadPoolExecutor(3) as pool:
            list(pool.map(lambda name: track(work, args.cache, tool, name), clips))

    torch.set_num_threads(6)
    reader = flare.load(args.model_dir, device="cpu")
    reader.encoder.to("mps")  # as Speechless runs it
    reader.device = "mps"
    preprocess = flcrops.CropParams.from_dict(reader.preprocess)
    for name in clips:
        vision, media = (json.loads((work / f"{name}.{s}.json").read_text()) for s in ("vision", "mediapipe"))
        result, plain = distances(vision, media)
        angle = np.random.default_rng(655).uniform(0, 2 * np.pi, 4)
        step = NUDGE * result["eye_pixels"] * np.stack([np.cos(angle), np.sin(angle)], 1)
        marks = {"vision_uncorrected": plain, "vision": [f and f["anchors"] for f in vision["frames"]],
                 "mediapipe": [f and f["anchors"] for f in media["frames"]]}
        marks["mediapipe_nudged"] = [m and np.array(m) + step for m in marks["mediapipe"]]
        result["phrases"] = decoded(name, work, marks, reader, preprocess)
        count = sum(len(words(p["spoken"])) for p in result["phrases"])
        result["words"] = count
        result["word_errors"] = {s: sum(edits(words(p["spoken"]), words(p[s])) for p in result["phrases"]) for s in SOURCES}
        result["words_unlike_mediapipe"] = {s: sum(edits(words(p["mediapipe"]), words(p[s])) for p in result["phrases"])
                                            for s in SOURCES[1:]}
        write_json(work / f"{name}.results.json", result)
        print(name, count, "words; errors", result["word_errors"], "unlike MediaPipe", result["words_unlike_mediapipe"], flush=True)
    print(f"Written to {work}/<clip>.results.json")


if __name__ == "__main__":
    main()
