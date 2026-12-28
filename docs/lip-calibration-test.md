# Trying lip calibration on your own lips

This is a test you run yourself, in Terminal (RR-664). To calibrate for daily use, choose Calibrate in Settings > Transcription > TrueWhisper instead. It answers two questions: does an adapter trained on your mouthing read you better than the standard model, and how many sentences does it take?

You need the lip-reading model (choose Lip reading or Both once in Settings > Transcription > TrueWhisper), Xcode and the Rust toolchain (see [TESTING.md](../TESTING.md#rust-workspace)). Everything stays on this Mac.

## 1. Record, about 5 minutes

Use the Terminal app, not an agent's session: macOS gives the camera to the app the command runs in. In the repository:

```bash
scripts/lipread/calibrate record
```

The first start builds the tools, which takes about ten minutes. macOS then asks whether Terminal may use the camera.

It shows 28 sentences, one at a time. Read the sentence first, then mouth it as you would to be read: every word, without a sound, facing the camera. There is nothing to press; about a second after you finish, the next one comes. When a take is of no use it says why, and you mouth the same sentence again.

- **r** records the last sentence again, for example after a slip.
- **q** stops. The same command goes on where you stopped.

Sit as you usually do, with your usual light. What you mouth has to be what is shown: a wrong word is learned as if it were right.

## 2. Compare, about 12 minutes

Quit lip reading first: leave voice input alone for five minutes, or choose Voice in Settings. Then:

```bash
scripts/lipread/calibrate compare
```

It trains on 6, 12 and 20 of the 20 practice sentences and has each result, and the standard model, read the other 8, which are never trained on. It trains three times on each number, because 8 sentences are few enough for luck to matter: on three different picks of 6 and of 12, and three times on all 20. At the end it prints a table like this one (made from recorded speech, not from mouthing):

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

- **Words wrong** counts words that were missed, added or read as another word, so lower is better. Luck is large: above, three trainings on the same 20 sentences are up to 6 words apart, so a difference of a few words between two averages says little.
- Compare the **averages** of 6 and 12 with 20 and with the standard model. If 12 is about as good as 20, the app need not ask for 28 sentences. If none is clearly better than the standard model, calibration does not help your lips yet.
- The table changes nothing: the app reads as it did before.

Control-C stops it. Nothing is lost but the time.

## 3. Keep or delete

```bash
scripts/lipread/calibrate status    # what is recorded, and which reader is in use
scripts/lipread/calibrate delete    # delete the recordings, the scores and the adapter
```

The recordings are small grey pictures of your face and lips with the sentence, in `~/Library/Application Support/relay-runner/lip-calibration`, readable by you only. The app's own calibration uses the same folder, so keep them if you want it to go on from them. Details are in [the specification](specs/lipread-calibration.md).
