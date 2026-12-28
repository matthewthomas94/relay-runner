#!/usr/bin/env python3
"""Cut one speaker's video into clips to try lip calibration without a camera (RR-664).

Needs ffmpeg and nothing else, from the repository root:

    python3 scripts/lipread/calibration-clips.py
    RELAY_LIPREAD_CLIPS=~/Library/Caches/relay-runner/lipread-reference/calibration-clips/clips.json \\
        RELAY_LIPREAD_CALIBRATION_DIR=/tmp/lip-calibration-clips scripts/lipread/calibrate record

The clips are of someone speaking aloud, so they show that calibration works from start to
finish and not what it gains for silent mouthing. They stay in the cache.
"""
from __future__ import annotations

import json
import subprocess
from concurrent.futures import ThreadPoolExecutor

from anchors import CLIPS
from reference import CACHE, check, download

# Start and end in seconds and the words spoken (Whisper medium.en on the audio), of the first 95 s
# and a little more of "Sam speaking English"; its licence is in spikes/lipread-runtime/ANCHORS.md.
SPOKEN = [
    (2.46, 6.22, "most about Wikipedia is the fact that it contains so much"),
    (6.22, 10.08, "knowledge in one place and it's so easy to access"),
    (10.82, 12.86, "I don't need to read the big books or"),
    (12.86, 17.06, "even go to the libraries paying so much to access knowledge"),
    (17.44, 21.14, "I can just punch in the words and I get what I want"),
    (21.58, 23.0, "so that is what is"),
    (23.0, 27.0, "amazing about Wikipedia and what I love so much I've been able to you know"),
    (27.68, 29.24, "get a lot of information"),
    (29.24, 32.04, "about Wikipedia and it's amazing"),
    (32.48, 34.7, "I've been able to achieve a lot through"),
    (34.7, 37.36, "the knowledge that I gained through Wikipedia"),
    (38.02, 40.74, "and it's even more exciting when I learn that"),
    (40.86, 42.76, "you know you can actually adjust Wikipedia"),
    (43.52, 45.56, "you know the knowledge that's"),
    (45.56, 49.56, "been added to Wikipedia was contributed by people like you"),
    (49.82, 52.66, "people like me so being able to actually contribute"),
    (52.66, 56.72, "the knowledge that I have is also an exciting part of Wikipedia"),
    (57.68, 60.16, "so what do I do for Wikipedia"),
    (61.76, 65.2, "well I've been editing Wikipedia for a while since 2011"),
    (66.14, 69.14, "I've been very interested in African cinema"),
    (69.74, 71.68, "you know African arts and theater"),
    (71.96, 75.94, "and that's basically what I contribute about in 2015"),
    (76.32, 78.54, "I co-founded the Nigerian Music Group"),
    (80.52, 84.6, "been in charge of outreach programs and it's a ton of workshops"),
    (89.96, 93.1, "that's basically what I've been into and it's been exciting"),
    (93.96, 95.66, "and right now I'm also working"),
    (95.66, 99.16, "on the Afro City project which aims"),
    (99.16, 103.4, "to bring other countries to contribute to content about African cinema"),
]
# The places of the test sentences in rust/relay-lipread/src/sentences.rs.
TEST = {2, 6, 10, 13, 17, 21, 24, 27}


def main() -> None:
    url, digest = CLIPS["sam"][:2]
    source = CACHE / "anchor-clips/sam.webm"
    source.parent.mkdir(parents=True, exist_ok=True)
    if not source.exists():
        download(url, source)
    check(source, digest)
    out = CACHE / "calibration-clips"
    out.mkdir(exist_ok=True)

    def cut(number: int) -> dict:
        start, end, text = SPOKEN[number]
        video = out / f"{number + 1:02}.mp4"
        # The speech goes on around a clip; a frozen first and last frame give the still mouth.
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", f"{start - 0.2:.2f}", "-t", f"{end - start + 0.4:.2f}",
                        "-i", str(source), "-an", "-vf",
                        "fps=25,tpad=start_duration=0.8:start_mode=clone:stop_duration=1.6:stop_mode=clone",
                        "-c:v", "libx264", "-preset", "veryfast", "-crf", "6", "-pix_fmt", "yuv420p", str(video)],
                       check=True)
        return {"text": text, "test": number in TEST, "video": str(video)}

    with ThreadPoolExecutor(4) as pool:
        clips = list(pool.map(cut, range(len(SPOKEN))))
    (out / "clips.json").write_text(json.dumps(clips, indent=1) + "\n")
    print(out / "clips.json")


if __name__ == "__main__":
    main()
