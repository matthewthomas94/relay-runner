# Lip calibration: its screen, its row in Settings (RR-665) and its step in onboarding (RR-666)

Rendered from the app's own views by `LipCalibrationRenderTests` and `OnboardingLipCalibrationTests` (see [TESTING.md](../../../TESTING.md)), not photographed in the running app. In the first four pictures and in `onboarding-step.png` the approved Figma frame is on the left and the app on the right. The word counts are examples.

| File | Shows |
|---|---|
| `screen-placing.png` | Placing the face, before anything is recorded (L/02). |
| `screen-sentence.png` | A sentence to mouth (L/03). |
| `screen-hint.png` | The same after a take that cannot be used (L/04). |
| `settings-row-states.png` | The Settings row in every state (L/08). |
| `settings-screen.png` | The screen in Settings: placing, a sentence, and the camera or the service stopped. |
| `settings-hints.png` | Every hint. In the last picture the face has been lost and the person is dimmed. |
| `onboarding-step.png` | The step in onboarding: the offer (L/01), and after the last sentence (L/05). |
| `onboarding-states.png` | From the camera step into the calibration screen, then the step when some sentences are recorded, when all are, and when onboarding runs again after a result. |
| `person.mp4` | The person following a recorded head, beside an agent orb. The clip ends and the person dims. |

What the app has beyond the approved frames:

- A trash button also while the calibration is half done, waiting or failed, because the pictures are kept from the first sentence on.
- Rows for a failed training, lip reading in use, a model that was not chosen, a camera macOS has not asked about, and a second round half done.
- "Lip calibration stopped" on the screen, with **Try again**.
- The step in onboarding for someone who comes back to it: **Carry on**, **Continue** when all sentences are recorded, and **Calibrate again**.

**Not done: the live check with a camera.** The person in `person.mp4` follows the head that `relay-lipread record` found in "Sandra speaking English and Guyanese Creole" by Wikitongues and Elise Lieberman (Wikimedia Commons, CC BY-SA 4.0). No picture of the clip is in this folder.
