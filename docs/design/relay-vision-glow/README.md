# Relay Vision glow: screen tools only, rendered on the GPU (RR-610)

## What changed

- **When it shows.** `ActionsConfirmBus` now lights ActionGlow only for tools
  that read or act on the screen: Relay Vision `screenshot` and `record`;
  Relay Desktop `snapshot`, `find`, `get`, `act` and `press`; Relay Actions
  `click`, `type`, `key` and `scroll`. Every other `tool_fired`
  (`set_working_on`, `app_status`, project lookups, `activate_*`,
  `toggle_board`, window listings) is ignored, though the bus still replies
  to the tools that wait for an answer.
- **Speech and listening win.** `StateMachine.setActionGlow` leaves the
  listening, recording and speaking states alone, so a screen tool during a
  voice turn or reply no longer swaps the overlay or the Workspace theme.
- **Rendering.** `PerimeterParticleField` keeps the same dot grid, colors,
  edge falloff, four-wave motion, breathing and pulse, but:
  - the grid is uploaded to a Metal buffer once per layout, and the
    per-dot wave math runs in a vertex shader (one instanced quad per dot,
    antialiased round edge in the fragment stage);
  - frames come from the host view's `CADisplayLink` (30–60 Hz) instead of
    a 30 Hz `Timer`;
  - only the band's dots are rasterized. The old path cleared, filled and
    copied a full-screen bitmap on the main thread every frame. The new
    clear is a tile-memory load action on the GPU. The band covers about
    84% of a 16:10 screen at the default thickness, so splitting the
    layer into four edge strips would save little and was not done;
  - the full-screen `CIGaussianBlur` at entry and exit is gone; a plain
    opacity fade remains;
  - the shader compiles once on a background queue when the first field
    is created, and each field draws one hidden frame after layout, so
    neither launch nor the first visible frame waits on Metal setup.

## Before / after

Measured on the user's Mac (Apple M4, 10 cores, built-in display) on
2026-12-02. Other agents were building at the same time (load average about
50), which inflates wall-clock figures; main-thread CPU time is the steadier
measure. The harness in `bench/` puts one perimeter panel per screen,
shows the glow three times over 10 s (visible 85% of each cycle) and
reports main-thread CPU time and the synchronous cost of `setActive(true)`.
"Old" is `PerimeterParticleField.swift` at `0a8d377f` compiled alongside the
new file.

### Instruments Time Profiler (`xctrace record --template 'Time Profiler'`)

Main-thread samples of the harness, bucketed by stack with
`bench/parse_time_profile.py`:

| | Old (CPU bitmap) | New (Metal) |
|---|---|---|
| Main thread in `renderFrame` | 849 ms | 163 ms |
| Main thread in `setActive`/`applyOpacity` | 9 ms | 6 ms |
| Potential hangs (Instruments) | 4.12 s, 13.35 s, 3.71 s (severe), all during the glow | one 0.55 s, after the last glow ended (process teardown) |
| Hottest main-thread leaves | `aa_render`, `argb32_mark_constmask`, `aa_cubeto` (CoreGraphics ellipse fill) | `mach_msg2_trap`, `objc_msgSend` (run loop) |

The old run drew at most 30 frames a second; the new one drew up to 60, so
the per-frame drop is larger than the totals suggest.

### Harness (no profiler attached, three or four runs each)

| | Old | New | No glow (baseline) |
|---|---|---|---|
| Main-thread CPU per visible second | 92–156 ms | 28–36 ms | 1.6 ms |
| ≈ Main-thread time per frame | ≥ 3–5 ms at ≤ 30 fps | ≈ 0.5 ms at 60 fps | — |
| `setActive(true)` (entry), per cycle | 1956–3516 ms | 0.6–29.6 ms | — |
| Longest main run-loop gap | 5.9–11.9 s | 0.24–0.36 s | 0.21 s |

The new renderer's longest gap matches the no-glow baseline, so it is the
machine's load, not the glow: no hitches at entry.

## Recording

`after-gpu-glow.mp4`: the new glow entering, running and leaving, recorded
with Relay Vision `record` from the harness's `demo` mode (a black backdrop
under the glow so nothing else on screen is captured). The installed
Relay Runner's own glow is excluded from captures, so only the new renderer
appears.

## Reproduce

```bash
mkdir /tmp/glow-bench && cd /tmp/glow-bench
cp <repo>/docs/design/relay-vision-glow/bench/{main,Stubs}.swift .
cp <repo>/Sources/relay-runner/Overlay/PerimeterParticleField.swift New.swift
git -C <repo> show 0a8d377f:Sources/relay-runner/Overlay/PerimeterParticleField.swift \
  | sed 's/final class PerimeterParticleField/final class OldPerimeterParticleField/' > Old.swift
swiftc -O -swift-version 5 -o bench Stubs.swift Old.swift New.swift main.swift
./bench old 10 3; ./bench new 10 3; ./bench none 10 3
xcrun xctrace record --template 'Time Profiler' --output new.trace --launch -- ./bench new 10 3
```
