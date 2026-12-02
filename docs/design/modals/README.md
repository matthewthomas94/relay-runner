# Workspace modals: no dot matrix, steady scrolling (RR-599)

Workspace modals (ticket detail, new and edit ticket, spike follow-ups, dialogs) no longer show the shimmering dot matrix behind them, and a long ticket scrolls at the display's frame rate.

## The backdrop

The dot layer is gone, along with the code only it used: `ProgramWorkspaceDotMatrixLayer` and its AppKit host view, the column-snake shimmer (`DotColumnSnakeAnimation`), and the particle renderer's `workspace` theme, full-bounds coverage and resting-dots helper. The dim and the blur are unchanged: black at 55% over the board, with the board itself blurred by 6 pt. `ProgramWorkspaceModalDimLayer` now draws the dim on its own, with the same shape and fade.

| | Still | Clip |
|---|---|---|
| Before | `ticket-detail-before.png` | `ticket-scroll-before.mp4` |
| After | `ticket-detail-after.png` | `ticket-scroll-after.mp4` |

The clips are screen recordings of the test harness below, not of the installed app: the real `ProgramBoardOverlayView` in a `BoardOverlayPanel` over a fixture board, with a long fixture ticket open. Each holds the modal still, scrolls it down and back, then holds again. They are cropped to the modal and the board around it.

## Why scrolling was janky

Profiling the scroll (with `sample`, on the harness) showed the cause was not the dots, the blur or the Markdown. Every scroll step moves the SwiftUI content hosted inside the modal's `NSScrollView`, and AppKit reports that as a change to the hosted view's safe-area insets. The `NSHostingView` followed it by scheduling an update through `setNeedsUpdateConstraints`, which bubbled up to the Workspace's root `NSHostingView`. So each frame the whole Workspace re-laid out, including an Auto Layout fitting pass over the scroll view's entire subtree. Before the fix, 29 of 50 main-thread samples taken during scroll frames were inside that root layout. After it, there were none.

The fix is one line in `BoardOverlayScrollContainer`: its hosting view sets `safeAreaRegions = []`. The scrolled content pads itself and never used the safe area. The same container backs the board columns, so they scroll without the root re-layout too. `testScrollingDoesNotLayOutTheHostAroundTheScrollView` scrolls a hosted `BoardOverlayScrollView` 40 times and checks that the host around it never lays out. A standalone reproduction (a SwiftUI `NSHostingView` wrapping a scroll view around another `NSHostingView`) showed the same thing: the outer host laid out on 199 of 200 scroll steps before the fix and on none after.

## Frame times

`RR599ModalScrollBenchmarkTests` (opt-in: `RR599_BENCHMARK=modal`) mounts the Workspace with a ticket-detail modal open. On each display frame it posts one 12-pixel scroll-wheel event to the modal, then lays out, displays and flushes the frame. Each run measures 360 frames of a 120 Hz display (8.33 ms budget).

Every run below was taken on the same Mac while other worker builds were compiling: about ten of them (load average 25 to 70) for all but the last two after runs, which ran at a load average near 10. Wall-clock times swing with that load, so **main-thread CPU time per frame** is the figure to compare. Late frames are frames that arrived more than 1.5 budgets after the one before.

| Run | Main-thread CPU per frame, median / p95 | Main-thread wall time per frame, median / p95 | Frame interval, median / p95 | Late frames |
|---|---|---|---|---|
| Before 1 | 4.15 / 5.36 ms | 35.11 / 81.21 ms | 37.50 / 87.44 ms | 316 of 359 |
| Before 2 | 4.63 / 7.43 ms | 24.74 / 87.66 ms | 27.57 / 92.83 ms | 263 of 359 |
| Before 3 | 4.60 / 7.74 ms | 38.44 / 146.64 ms | 40.49 / 156.61 ms | 280 of 359 |
| Before 4 | 4.36 / 6.19 ms | 16.92 / 60.47 ms | 19.55 / 62.62 ms | 240 of 359 |
| After 1 | 1.44 / 2.63 ms | 1.41 / 24.93 ms | 8.33 / 57.55 ms | 100 of 359 |
| After 2 | 1.35 / 1.89 ms | 1.15 / 7.16 ms | 8.33 / 24.64 ms | 61 of 359 |
| After 3 | 1.15 / 1.61 ms | 1.10 / 4.30 ms | 8.33 / 13.78 ms | 20 of 359 |
| After 4 | 1.21 / 1.58 ms | 1.15 / 5.64 ms | 8.33 / 35.70 ms | 48 of 359 |
| After 5, lighter load | 1.19 / 1.40 ms | 1.06 / 1.69 ms | 8.33 / 8.33 ms | 1 of 359 |
| After 6, lighter load, rebased on RR-593 | 1.12 / 1.29 ms | 0.98 / 1.25 ms | 8.33 / 8.33 ms | 5 of 359 |

The main thread now does about a quarter of the work per scroll frame, and the median frame lands on the display's 8.33 ms cadence instead of every 20 to 40 ms. Before the fix, each frame's wall time was several times its CPU time, so the main thread also spent long stretches blocked. After it, the two match. The late frames that remain after the fix follow the load from the other builds: 100 down to 20 across runs under heavy load, and 1 to 5 under light load, and their single worst stalls of 50 to 475 ms are scheduling pauses, not app work.

Three earlier baseline runs, taken before the harness recorded CPU time, showed the same picture: 12.70, 30.96 and 48.70 ms median wall time per frame, with 188 of 359, 288 of 359 and 229 of 303 frames late.

These are main-thread figures from inside the process. The window server's compositing cost is not included. The removed dot matrix (five full-surface shape layers animating their opacity behind the modal) only ever added to that cost.

## Regenerating

```bash
swift build --jobs 8 --build-tests
RR599_BENCHMARK=modal RR599_BENCHMARK_OUT=/tmp/modal.txt \
  swift test --skip-build --filter RR599ModalScrollBenchmarkTests
```

`RR599_BENCHMARK_HOLD=8` holds the open modal still for 8 s before and after scrolling, for a screen recording. `RR599_BENCHMARK_MARK=/path` creates that file as the modal is ready, so a recorder or profiler can start then.
