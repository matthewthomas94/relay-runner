# Session wheel: the voice input tile (RR-662)

The open Settings submenu, with one voice input tile before Keep Awake, Autoplay and Remote mode. Each click goes on to the next choice: Voice is a microphone, Lip reading is a camera, and Both is a person speaking. The icon is orange once the choice is in effect, and the notch names it under the pointer. Rendered from the app's own view by `SessionWheelTests.testWheelRendering`, not photographed in the running app.

| Image | State |
|---|---|
| `voice.png` | Voice is in effect. |
| `true-whisper.png` | Lip reading is in effect. |
| `both.png` | Both is in effect. |
| `both-pending.png` | Both is chosen and waits for its model or for the recording to end, so its icon is white. |
| `both-failed.png` | The download for Both failed. |
