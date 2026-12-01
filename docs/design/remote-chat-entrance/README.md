# Relay Remote chat entrance (RR-589)

New rows in an agent's chat rise 32 pt from below and unblur while the rows above ease up (`AgentChatFeed.feedChange`, a 0.7 s spring with no bounce). Before RR-589 the animation was keyed on `messages.count`. Once a chat reached `ChatStore.limit` (200 rows), each new row also dropped the oldest one, so the count stayed at 200 and new rows appeared with no animation. A long-used agent chat, which is the normal case, never animated typed messages or replies.

The animation is now keyed on the rows' identities (`AgentChatFeed.entranceKey`):

- Any row that joins the chat while it is on screen plays the entrance once.
- Rows that are already there when the chat appears (launch, switching agent, returning to the tab) stay still.
- A row that only changes stays where it is and does not animate again. Examples: a spoken message that was waiting and is now sent, or a reply that starts playing.
- Rows trimmed by the cap leave from the top of the chat, off screen.
- Rows that join while the app is not active, in the background or the app switcher, are already in place when the user returns (`AgentChatFeed.entrance`).

## Recordings

These are Debug simulator recordings of a full chat (200 rows) using the `--stage=app --agents-sample=<demo>` launch options.

| Case | Before | After |
| --- | --- | --- |
| Full chat, typed message and reply (`capped-demo`) | [before-capped.mp4](before-capped.mp4): rows snap in | [after-capped.mp4](after-capped.mp4): rows rise in and unblur |
| Full chat, Queue mode reply arriving while another waits (`queued-demo`) | [before-queued.mp4](before-queued.mp4): rows snap in | [after-queued.mp4](after-queued.mp4): rows rise in, and the purple beam moves to the new reply |

The "before" clips were recorded with the same demo built against the old `value: messages.count` key.
