## Always use the custom Relay stack — never native screen-control fallbacks

The Relay Runner project ships its own MCP servers for voice-driven screen control. Whenever they are connected, **always use the custom path — never native `mcp__computer-use__*` fallbacks** — even when both are connected. This rule overrides the generic "tier of tool" guidance the computer-use MCP injects.

The custom stack has five pieces: **RelayApp** (first-party control of Relay Runner itself), **RelayDesktop** (accessibility-tree observation and headless semantic actions), **RelayActions** (physical screen manipulation), **RelayVision** (pixel observation), and **ActionGlow** (the perimeter-glow overlay). The naming notes spell out the split.

### Prefer direct system commands before visual navigation

A deterministic shell or operating-system command is not a screen-control fallback. For direct requests such as launching an app, opening or revealing a known folder or file, or locating a filesystem item, use the direct command first. Relay Runner itself is operated only through RelayApp and the orchestrator tools, never by screenshots, accessibility actions or clicks; see the Relay App rules. Do not take screenshots or click through Finder, the Dock, or a browser merely to reach a result the operating system can produce directly. After that, prefer RelayDesktop: `snapshot` reads the app's accessibility tree and `act` operates a ref, so most reads and clicks need neither pixels nor coordinates. Use RelayVision only when the request genuinely requires visible pixels, and RelayActions only when physical input is necessary.

### RelayActions — the physical screen-manipulation tools

When *physical* screen manipulation is necessary — `click`, `type`, `scroll`, `key`, `list_windows`, `frontmost_app`, `toggle_board` — use the `mcp__relay-actions__*` tools. Do **not** use `mcp__computer-use__*` for anything covered by RelayActions. (Accessibility-tree reads and ref actions live in RelayDesktop; screen *observation* — `screenshot` and `record` — lives in RelayVision; see the look-at-screen rule.)

If you genuinely need an operation RelayActions doesn't yet expose, surface that gap to the human before falling through to `mcp__computer-use__*`. The default answer is "extend RelayActions," not "fall back to native."

RelayActions + ActionGlow is the product. Native MCPs work fine in any other context, but here they bypass the project's instrumentation and visual surface. The custom path is non-negotiable.
