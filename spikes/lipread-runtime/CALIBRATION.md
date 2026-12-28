# Can this Mac train a personal lip-reading adapter? (RR-664)

Date: 2026-12-25. macOS 27.3 on an Apple M4 with 24 GB, MLX 0.32.2 through mlx-rs 0.34, FLARE Large as in [`docs/specs/lipread-pipeline.md`](../../docs/specs/lipread-pipeline.md). What came of it is in [`docs/specs/lipread-calibration.md`](../../docs/specs/lipread-calibration.md).

## Result

Yes, well inside the limits. Training on 20 sentences of about 3 s and testing on 8 takes **99 s** and **2.9 GB** at the peak (MLX's own count; 3.2 GB for the whole process), against the aims of 10 minutes and 8 GB.

Whether it helps depends on the speaker. **All of the clips are of people speaking aloud, so none of this shows what calibration gains for silent mouthing.** That needs the user's own recordings; see [the guide](../../docs/lip-calibration-test.md).

## One training step

A rank-8 adapter on the 12 linear layers of each of the 18 conformer layers, 4.6 million numbers. The two video frontends are run but not differentiated. One sentence at a time, gradients averaged over four.

| Precision | Sentence of 63 to 148 frames, frontends and step | Peak memory |
|---|---|---|
| FP32 | 0.35 to 0.7 s, most 0.45 s | 1.8 to 2.2 GB |
| FP16 | 0.4 to 0.55 s | 2.2 to 2.5 GB |

FP16 is no faster here and its gradients are rounder, so training runs in FP32. `serve` and the test go on in FP16.

**Gradients** were checked against finite differences: the loss was measured a step ahead and a step behind along the gradient, whose length the difference must equal. On a real sentence in FP32:

| Step | First factors: 0.06301 | Second factors: 0.12565 |
|---|---|---|
| 0.3 | 0.06259 | 0.12251 |
| 0.1 | 0.06306 | 0.12568 |
| 0.03 | 0.06327 | 0.12604 |
| 0.01 | 0.06310 | 0.12603 |

`gradients_match_finite_differences` in `rust/relay-lipread/src/training.rs` repeats it on made-up pixels, and checks that a new adapter changes nothing and that a merged one reads as it did in training. The decoder's scores for a whole sentence at once agree with those of the token-by-token decoder to 0.00001.

## Choosing the settings

On 49 pieces of "William speaking English" (see [`ANCHORS.md`](ANCHORS.md) for the clips), so as not to use the speaker of the final test. Each row is a random choice of practice sentences, and the word errors on sentences outside it.

| Practice | Standard | 1e-4 | 3e-4 | 1e-3 | 3e-3 |
|---|---|---|---|---|---|
| 20, first choice (287 words) | 66 | | **39** | 45 | 336 |
| 20, second choice (236 words) | 64 | 61 | **48** | 52 | |
| 12, ten epochs (346 words) | 84 | | 67 | **65** | |
| 6, ten epochs (408 words) | 99 | | 94 | **79** | |

3e-3 destroys the model. 3e-4 is best with 20 sentences and leaves the most room. That fewer sentences did better at the higher rate comes from their fewer steps, which a minimum of 50 steps mends:

| Practice at 3e-4 (297 words) | Standard | Ten epochs | 50 steps |
|---|---|---|---|
| 6 | 69 | 68 | **60** |
| 12 | 69 | 55 | **47** |

So: a learning rate of 3e-4, ten epochs, and at least 50 steps. These sentences follow one another in one talk and share its words, so the gain may be larger than for unrelated sentences.

## The test

`scripts/lipread/calibration-clips.py` cuts 28 pieces out of "Sam speaking English", which had no part in the settings: 20 to train on and 8 with 73 words to test with. The recorder kept all 28. `relay-lipread train` then found:

| | Words wrong | Word error rate |
|---|---|---|
| Standard model | 27 of 73 | 37.0% |
| With the adapter | 26 of 73 | 35.6% |

One word fewer is not enough, so the standard model stayed in use. The run took 99 s, 2.86 GB at MLX's peak.

The same with 28 pieces of William, for the other outcome: 26 of 88 words wrong with the standard model and 24 with the adapter, which was kept and which `serve` then used. The settings were chosen on this speaker, so it shows that the path works and not how much is gained.

`scripts/lipread/calibrate compare` on Sam's clips, in 12 minutes:

```text
Sentences  Pick     Word error rate  Words wrong  Training time
standard   -                  37.0%     27 of 73              -
6          1                  26.0%     19 of 73           56 s
6          2                  32.9%     24 of 73           57 s
6          3                  27.4%     20 of 73           54 s
6          average            28.8%     21 of 73           56 s
12         1                  38.4%     28 of 73           74 s
12         2                  30.1%     22 of 73           75 s
12         3                  39.7%     29 of 73           72 s
12         average            36.1%   26.3 of 73           74 s
20         1                  32.9%     24 of 73           73 s
20         2                  38.4%     28 of 73           71 s
20         3                  30.1%     22 of 73           72 s
20         average            33.8%   24.7 of 73           72 s
```

- Every average is better than the standard model, by 1 to 6 words of 73.
- The three trainings on the same 20 sentences are 6 words apart, and the picks of 12 are 7 apart. That is as much as the differences between the averages, so this table does not say how many sentences are enough.
- The words are a machine transcript, cut out of running speech, and some sentences begin or end in the middle of a phrase.

## How dark is too dark

Every take of both speakers, darkened with a little noise added, read by the standard model at beam 4:

| Brightness | William: mean of the face crops, words wrong of 278 | Sam: the same, of 243 |
|---|---|---|
| as filmed | 79, 81 wrong | 98, 104 wrong |
| 50% | 40, 85 | 49, 107 |
| 35% | 28, 90 | 34, 121 |
| 25% | 20, 98 | 25, 130 |
| 15% | 12, 121 | 15, 132 |
| 10% | 8, 154 | 10, 140 |

The recorder refuses a take below 30. As filmed, both speakers are far above that, also William, whose room is dim.

## Repeating it

The commands are in [TESTING.md](../../TESTING.md#rust-workspace). The clips, the crops and the adapters stay outside the repository.
