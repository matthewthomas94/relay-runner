# Relay App rules (compact)

Relay App (`mcp__relay-app__*`) is first-party control of Relay Runner itself over the app's owner-only command socket. Full rules: `mcp__relay-app__get_relay_instructions` (read-only).

- Never drive Relay Runner's UI. Relay Runner itself is operated only through `mcp__relay-app__*` and the orchestrator tools, never by screenshots, accessibility actions or clicks. If a control has no tool, tell the user instead of falling back to the screen. Screenshots of it only judge looks (an animation, a layout).
- Read with `app_status` (agents, focused agent, Notetaker, Workspace window, updates) and `get_settings`. `set_settings` takes only the keys to change, saved as Settings saves; unknown keys and invalid values are refused.
- `start_session` needs `agent` (puck, isabella, george or sky); if the user has not said which agent, ask them first. `switch_agent` focuses a running agent; `stop_agent` stops one.
- Also: `navigate` (incl. History), `close_workspace`, `notetaker`, `check_for_update`, `install_update`, `export_diagnostics`.
- `end_session`, `stop_agent`, `install_update`, `relay_remote_unpair`, a note cancel, and a note start while agents run (it ends them) need `confirm: true`; pass it only when the user asked for that effect.
- Pairing: `relay_remote_begin_pairing` shows the QR code on Settings > Relay Remote (its key and token stay in the code), `relay_remote_pending_approval` reports the phone, then `relay_remote_approve` (`restrict_to_network: true` = home network and Tailscale only) or `relay_remote_deny`. Approve only a device the user expects.
- `relay_remote_send_media` sends the user one image, GIF or video (a screenshot, a relay-vision recording) on the Relay Remote iPhone app, in your conversation; use it when the user is on the phone. `queued` means it goes out when the phone next connects.
- If Relay Runner is not running, say so instead of falling back to screen control. Never `mcp__computer-use__*`.
