# Dot matrix: Gate Shift (RR-562)

The Mac app's dot-matrix hover backgrounds and skeleton loaders now play Gate Shift, the `dotm-circular-7` loader from the dotmatrix registry, in place of the column-snake shimmer. The dissolve in and out is unchanged.

- **Reference:** `https://dotmatrix.zzzzshawn.cloud/r/dotm-circular-7.json`, identical to `public/r/dotm-circular-7.json` in `github.com/zzzzshawn/matrix` at commit `e30b80a9c5e6fe388ecbbbac15abfd14f24d0dd3`.
- **Code:** `DotGateShiftAnimation` and `FluxDotLayers` in `Sources/relay-runner/Overlay/FluxDots.swift`.
- **Not changed:** the Workspace modal backdrop keeps the column-snake shimmer (`DotColumnSnakeAnimation`); it is neither a hover nor a skeleton. The iPhone app is out of scope.

## The pattern

Each dot's opacity is `0.08 + 0.84 × blend`, with x and y counted from the centre dot of its 5 by 5 cell and t the cycle phase × 2π:

- `petal = (0.5 + 0.5·cos(5·angle − 1.7t))^2.2`
- `ring = 0.5 + 0.5·cos(3.3·radius − 1.2t)`
- `chord = 0.5 + 0.5·cos(1.6·(x + y) + 1.35t)`
- `blend = 0.68·petal + 0.22·ring + 0.1·chord`

A cycle lasts 1.6 s ÷ 1.8, about 0.89 s. The waves do not close on themselves, so at the end of each cycle the pattern snaps back to its start, as the reference does. That snap is the shift.

Each of the 25 places in a cell has one shape layer holding every dot at that place across the field. Core Animation moves its opacity through 48 precomputed levels a cycle, so nothing runs per frame in the app. Under Reduce Motion the layers hold the start of the cycle.

## Choices

`tiling-options.png` compares the four options on a Settings row, a tab, a text bar, an icon and a card-sized field. It is a simulation of the formula with the dots brightened to make the patterns easy to read, not a capture of the app.

- **Chosen: 5 by 5 cells tiled on the existing dot grid, every cell in step, corner dots kept.** The lit groups shift together, which reads as the crisp shutter the reference has.
- **Circular cells (corner dots dropped), as the reference draws a single cell:** rejected. The gaps where four cells meet scallop the edge of a hover fill and knock dots out of two-row text bars, so a fill no longer shows the shape it stands for. The corner dots play the same formula instead.
- **A phase offset per cell:** rejected. It reads as a soft random shimmer again.
- **One field-wide set of waves:** rejected. On a wide row it becomes broad beams sweeping from the centre with large dark areas, and every dot would need its own animation.

## Before and after

These are off-screen renders, not captures of the installed app: `DotFieldRenderTests` films the real `FluxDotsView` and `SkeletonLoaderView` layer trees with Core Animation's own renderer, at each surface's size, on the app's neutral-1 background. The surrounding labels, icons and panel glass are not drawn. Hover fields are filmed at 4x and the loader at 2x.

| Surface | Stills | Before | After |
|---|---|---|---|
| Settings sidebar row hover (170 × 48 pt) | `settings-row-hover.png` | `settings-row-hover-before.mp4` | `settings-row-hover-after.mp4` |
| Workspace tab hover (84 × 28 pt) | `workspace-tab-hover.png` | `workspace-tab-hover-before.mp4` | `workspace-tab-hover-after.mp4` |
| Workspace first-load skeleton (1,180 × 640 pt) | `skeleton-loader.png`, `skeleton-loader-detail.png` | `skeleton-loader-before.mp4` | `skeleton-loader-after.mp4` |
| Reduce Motion (row and tab) | `reduce-motion.png` | | |

Each recording dissolves in, holds for 1.9 s and dissolves out. In the stills the same dots are present at the same moments of the dissolve before and after.

## Cost

Drawing cost for one frame, GPU included. The first two columns are the median of six runs alternating the old and new builds on the same Mac; the mid-dissolve column is a single run of the new build with half the dots present. This is the off-screen renderer's time, a stand-in for the window server's work; it was not measured with Activity Monitor on the installed app.

| Surface | Before | After | After, mid-dissolve |
|---|---|---|---|
| Settings row hover | 1.34 ms | 1.05 ms | 1.22 ms |
| Workspace tab hover | 0.51 ms | 0.41 ms | 0.46 ms |
| Skeleton loader | 3.52 ms | 2.87 ms | 4.02 ms |

A field has 25 animating layers where it had 120. The presence cohorts now mask the field instead of wrapping its layers, and the mask is attached only while dots are arriving or leaving (0.45 s in, 0.35 s out). That is the one place the cost can rise: a full-window loader costs about 14% more per frame than the old shimmer for the length of its dissolve. A field with no dots showing is hidden outright.

## Regenerating

```bash
RELAY_DOTS_RENDER_DIR=/tmp/dots swift test --filter DotFieldRenderTests
ffmpeg -framerate 30 -i /tmp/dots/settings-row-hover/frame-%03d.png -c:v libx264 -pix_fmt yuv420p out.mp4
```

The test writes one folder of PNG frames per surface and `costs.txt`.
