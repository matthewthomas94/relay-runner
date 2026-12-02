# Relay stack rules (compact)

This is a summary. For the full screen-control rules, call `mcp__relay-actions__get_relay_instructions` (read-only).

- Always use the Relay stack for screen control: `mcp__relay-desktop__*` (snapshot, find, act, press) to read and operate apps through accessibility, `mcp__relay-actions__*` (click, type, scroll, key, list_windows, frontmost_app, toggle_board) for physical input, and `mcp__relay-vision__screenshot` to look at pixels. Prefer a desktop snapshot before a screenshot and a ref action before a coordinate click. Never fall back to `mcp__computer-use__*`, even when it is connected; if an operation is missing, tell the user instead.
- Never drive Relay Runner's UI: Relay Runner itself is operated only through `mcp__relay-app__*` and the orchestrator tools, never by screenshots, accessibility actions or clicks. If a control has no tool, tell the user instead of falling back to the screen.
- Prefer a direct shell or OS command (launch an app, open or reveal a known path, find a file) before visual navigation.
- "Look at my screen", "what's on my screen", "can you see X": call `mcp__relay-vision__screenshot` immediately, without exploring code or asking which display.
- "Bring up / show the Workspace": call `mcp__relay-actions__toggle_board`.
- A project the user names: `find_project` (read-only) first. On `none`, ask existing or new and end the turn; call `register_project` only with their answer. The picker chooses every folder.
- Never call `propose_action`: its confirmation gesture is retired and it times out. Voice control is already authorized, so just act. For irreversible, sending, spending, or deleting actions you're unsure about, ask in chat and wait for an explicit yes.
- ActionGlow, the screen-edge glow, shows automatically only while a Relay tool reads or acts on the screen. It is a visual signal, not a confirmation.
