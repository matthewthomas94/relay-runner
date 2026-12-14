# Provider setup and parity

Relay Runner supports Codex and Claude Code as equivalent session providers. The provider CLI still controls account access, model availability, upstream data handling, and its own command behavior.

## Setup

| | Codex | Claude Code |
| --- | --- | --- |
| Executable discovery | Bundled Codex executable in ChatGPT.app or Codex.app, then the standalone CLI in Relay's bin (`~/Library/Application Support/relay-runner/harnesses/codex/bin/codex`), `~/.local/bin/codex`, `/opt/homebrew/bin/codex` and `/usr/local/bin/codex`, followed by configured command resolution. | Configured command, then `~/.local/bin/claude`, `/opt/homebrew/bin/claude`, `/usr/local/bin/claude`, the npm global prefix, and `claude` on the PATH your shell profile sets. |
| Install during setup | When Codex is chosen and no Codex CLI is found, Relay Runner installs the standalone Codex CLI into Relay's bin through `relay-rs harness-update` with the official installer in non-interactive mode, which leaves your shell profile alone. A Mac needs neither ChatGPT.app nor Codex.app. Claude Code is never installed for a Codex user. | When Claude is chosen and missing, Relay Runner reads Claude's native release manifest, downloads the Apple silicon binary in the app (byte progress, resume, system proxy, SHA-256 from the manifest), requires Anthropic's Developer ID signature, and runs `claude install`, which places `~/.local/bin/claude`. No Git, Node, Homebrew or administrator rights are needed. |
| Authentication check | Onboarding and Settings check for `~/.codex/auth.json`. Session startup verifies a ChatGPT login with `codex login status` and starts sign-in when needed. | Onboarding, Settings and every launch use the [subscription-only gate](#subscription-only-authentication). A keychain login or `loggedIn` status alone is not enough. Setup can finish without sign-in; session startup starts sign-in when needed and rechecks the gate. |
| Manual sign-in | `codex login` ("Sign in with ChatGPT" in onboarding) | `claude auth login --claudeai` with your Claude.ai subscription account |
| Relay install | Relay skills and the Relay Actions, Relay Vision, and orchestrator MCP helpers are registered for the available CLI. | Same. |

Relay Runner does not read provider credential values. It checks the local presence needed to avoid launching directly into an authentication failure.

## Harness updates at session start

Every new session started by Relay Runner (embedded or external Terminal) waits for a harness update before model resolution, subscription checks, and provider launch. The Workspace terminal shows update progress while the UI remains responsive. Ending the session during this step prevents the pending launch. An update failure stops startup with a retry message; Relay does not silently launch a stale executable. Running sessions are not restarted by this preflight.

Codex uses the [official standalone installer](https://learn.chatgpt.com/docs/codex/cli) when the selected executable is bundled inside ChatGPT.app or Codex.app, or is a standalone installation. Relay places its launcher under `~/Library/Application Support/relay-runner/harnesses/codex/bin` and launches the refreshed executable. The signed desktop app bundles are not modified. If the desktop bundle contains a newer version than the public standalone release, Relay keeps using that newer bundled version after checking for the update. An unrecognized custom Codex executable stops with guidance to choose the default command.

Native Claude Code installations run [`claude update`](https://code.claude.com/docs/en/setup#update-manually), respecting the configured release channel. Homebrew installs of either provider run the owning Homebrew's update and upgrade commands for that provider package; npm installs update that provider package in its existing global prefix. Update commands have time limits and are serialized per provider. They do not change sign-in or enable API billing.

## Subscription-only authentication

Relay Runner sends model requests only through the user's own provider subscription: a Claude.ai Pro, Max, Team or Enterprise plan, or a ChatGPT sign-in for Codex. It never uses an API key, cloud-provider account, gateway or other pay-as-you-go credential, and never falls back to one.

### Claude

Claude Code accepts several credentials, and `claude auth status` alone does not prove which one a launch uses. Before every Relay-owned Claude process starts — the embedded foreground session, workers, reviews, spikes, the messenger, sidecar research, the continuity agent and note summaries — Relay Runner's subscription gate (`relay-rs claude-subscription`, shared with the daemon through `rust/relay-services`) decides readiness from:

- the environment the process will receive: `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, a non-Anthropic `ANTHROPIC_BASE_URL`, `CLAUDE_CODE_USE_BEDROCK`/`VERTEX`/`FOUNDRY`, `AWS_BEARER_TOKEN_BEDROCK`, `ANTHROPIC_FOUNDRY_API_KEY`, `ANTHROPIC_PROFILE` or `ANTHROPIC_FEDERATION_RULE_ID` block the launch;
- Claude settings that apply to the launch (managed, user, project and local): the same names in `env`, `apiKeyHelper`, or `forceLoginMethod: "console"` block it;
- an active Anthropic workload-identity-federation profile, which blocks it;
- `claude auth status --json`, run with that environment and working directory: it must report a first-party claude.ai login with a Pro, Max, Team or Enterprise plan and no API-key source.

Anything else fails closed with the fix to make and no credential values. When foreground startup needs sign-in, Relay runs `claude auth login --claudeai` in the same terminal and rechecks before starting Claude. Configuration that selects API or cloud billing still stops startup with the required fix; background work records the message on the run. Relay Runner does not strip the user's credentials to get past the gate.

A long-lived `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token` is a subscription credential per Anthropic's documentation, but Claude Code 2.1.239 reports no plan for it, so the gate treats it as unverified and asks for a `claude auth login` sign-in instead. It passes automatically if a future Claude Code reports its plan.

### Codex

Foreground Codex startup checks that `codex login status` reports `Logged in using ChatGPT`. If needed, it runs `codex login` in the same terminal with `forced_login_method="chatgpt"`, rechecks, then resolves the selected model family and starts the session with the same login restriction. Relay Runner no longer forwards `OPENAI_API_KEY` to the continuity agent or note summaries. Workers, reviews and the messenger still inherit the launching environment, so equivalent Codex launch gates for those processes are still owed before Relay Runner as a whole can claim to be subscription-only.

## Models and effort

Relay Runner stores stable product choices rather than freezing transient concrete model ids.

### Codex

- Families: Astra, Sol, Terra, and Luna. Terra returned with GPT-6.1 Terra in Codex 0.165.0; an older Codex catalog without it stops launch instead of falling back to Sol.
- Before launch, Relay Runner asks the installed Codex catalog to resolve the newest account-visible concrete model in the selected family.
- Astra and Sol expose Low, Medium, High, Extra High, Max, and Ultra.
- Terra and Luna expose Low, Medium, High, Extra High, and Max. GPT-6.1 Terra does not offer Ultra; its extra `none` effort is not exposed.
- The resolved value is passed as Codex `model_reasoning_effort`.

Availability, especially newer families and Ultra effort, depends on the user's Codex plan and installed catalog. A failed family resolution stops launch with an explicit error instead of silently choosing another family.

### Claude

- Stable choices: Fable, Opus, Sonnet, and Haiku. These are Claude Code aliases that resolve to the newest model in each family that the installed CLI knows, so new releases need a current CLI (`claude update`) rather than a Relay Runner change.
- The picker lists model kinds, not versions. A pinned model saved by an earlier version, such as `claude-fable-5-2`, is read as its kind (`fable`) and runs that kind's newest model.
- Fable, Opus, and Sonnet expose Low through Max, including Extra High.
- Haiku exposes Low.
- The chosen values are passed with Claude's `--model` and `--effort` flags.

Fable requires an eligible plan or usage credits and is unavailable with zero data retention. Claude model availability remains subject to Anthropic's account and product rules.

The messenger model and sub-agent sizing are selected independently. Shared worker effort values are Low, Medium, High, and Extra High; Max must not be inferred as a Codex worker value until Codex support is verified.

## Session permissions

**Bypass agent permission prompts** is enabled by default for smooth voice operation:

- Codex: `--dangerously-bypass-approvals-and-sandbox`
- Claude: `--dangerously-skip-permissions`

Disable the setting to retain each provider's normal per-tool approval flow. This provider flag is independent of macOS Microphone, Accessibility, Input Monitoring, and Screen Recording permissions.

### Answering approvals and questions in the chat

When a provider stops to ask for a decision, the Agents page chat shows it as a card and answers it there (RR-636); the terminal beside it shows the same prompt in full. Relay Runner reads the prompt from the agent's own terminal screen and answers by sending the keys the person would press in that terminal. Before every key it reads the screen again and sends nothing unless the card's prompt is still there, and it waits for the screen to show each key's effect before the next one. A prompt answered in the terminal pane closes its card, and the chat records the answer the terminal shows, such as "Allowed · swift test" or "Answered · Chat view". Anything the chat cannot read, such as a picker, a sign-in or a screen it does not know, keeps the "needs you in the terminal" banner with **Open terminal**.

Neither provider's hooks are used to answer. Claude Code's `PermissionRequest` hook can allow or deny a call, but a hook that waits for the chat leaves the terminal without its prompt, so an answer in the terminal pane could not close the card. Codex 0.167.0 has no approval hook.

| | Claude Code | Codex |
| --- | --- | --- |
| Evidence | Screens recorded from Claude Code 2.1.346 (fullscreen TUI) in a pseudo-terminal, every call denied: `tests/RelayRunnerTests/AgentPromptFixtures.swift`. | Codex's own TUI snapshots at `rust-v0.167.0` (openai/codex `086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a`), `codex-rs/tui/src/chatwidget/snapshots` and `bottom_pane/approval_overlay.rs`. Codex was not run, so the Codex cards have no live verification yet. |
| Requests with a card | Bash commands, Edit, Write, WebFetch (asked by its web-fetch agent) and MCP tools. Other titles, such as reading outside the project, keep the banner. | "Would you like to run the following command?" and "Would you like to make the following edits?". Network access, permission grants, input to a running terminal and MCP elicitation keep the banner. |
| Allow | Option `1. Yes`, key `1` (a digit picks and confirms at once). | `Yes, proceed`, key `y`. |
| Allow for this session | The provider's own wording on the button: `Yes, and don't ask again for: <command>`, `… for this tool in this project`, `… for <host>`, or `Yes, and switch to accept edits … for this session` for file changes, by its digit. `Yes, and switch to auto mode` is not offered. | `Yes, and don't ask again for commands that start with …` (`p`), `… for this command in this session` (`a`) or `… for these files` (`a`). Absent from some prompts, such as a multi-line command. |
| Deny | `No` (key `4` or `3`) or `No, and tell Claude what to do differently`. Claude then asks "What should Claude do instead?". | `No, and tell Codex what to do differently`, key Esc. `No, continue without running it` is not offered. |
| Tell it what to do instead | Deny, then the text box's words as the next message. Claude's own "tab to amend" route is not used; while the person is amending an option in the terminal the card sends nothing. | Deny (Esc), then the words as the next message. |
| Questions | AskUserQuestion: single choice (a digit answers), multi-select (arrows and Space tick, the `Submit` row sends), the free-text "Type something else" option (typing into it ticks it in a multi-select), several questions as tabs (Left and Right, a single choice moves to the next tab, then "Submit answers"). The tab showing is read from its inverse video. 2.1.346 draws no "Chat about this" row, so the card shows that link only when the screen offers one. | `request_user_input` exists (`Question 1/1`, numbered options, "None of the above" with notes) but is only offered in the collaboration modes that enable it, and Relay launches Codex in the default mode. It keeps the banner. |
| Recorded answer from the terminal | Denied when "What should Claude do instead?" follows the call in the transcript, otherwise allowed; questions from "Answered Claude's questions: · question → answer". | "✔ You approved codex …" or "✗ You canceled the request …". |

Prompts only appear with **Bypass agent permission prompts** off, apart from questions, which both settings show. Relay Remote does not show the cards yet. The iPhone would need the parsed prompt (kind, subject, detail, options and which is highlighted, the question tabs) sent over the Relay Remote protocol with each update, and an answer frame naming the card's fingerprint and the action, which the Mac would answer through the same screen checks.

### Reaching registered projects from the general session

A session started from the built-in general-tasks project keeps that folder as its working directory, but it can read and edit every registered project. It can also author tickets and dispatch workers in any of them. The authority is membership in the project registry plus the user naming the project. Nothing outside the registry is granted. Project sessions stay bound to their own project, and daemon workers still launch per repository.

At launch, for both providers:

- Every available registered project except general-tasks is passed as `--add-dir=<path>`, once per path. The `=` form is required. Claude's `--add-dir <directories...>` is variadic, so with a space it also swallows the following prompt argument; with Claude Code 2.1.319, `claude --add-dir /tmp auth status` treats `auth` and `status` as directories. Codex accepts either form.
- `RELAY_PROJECT_SCOPE_TOKENS` holds a JSON object that maps each registered repository path to its confirmed scope token. The session's own `RELAY_PROJECT_SCOPE_TOKEN` is still exported. The orchestrator MCP's `dispatch_ticket`, `session_capture` and note tools pick the token that matches `repo_path`, and an explicit `project_scope_token` argument still wins. Shell commands, such as calls to the daemon ticket writer, read the same variable.
- A project registered after launch gets its token from `mcp__relay-actions__project_scope_token`. Codex and Claude call the same tool. The app issues a token only when the calling session's `RELAY_CONTEXT_ID` is the general-tasks context, and only for a registered project; any other path is refused.
- The daemon validates every token per call, exactly as before. A token for a removed, moved or unavailable project stops validating straight away.

How each provider grants the directories:

| | Claude Code | Codex |
|---|---|---|
| At launch | `--add-dir=<path>`. Files there are readable without a prompt, and edits follow the permission mode. Claude also loads each added directory's `.claude` skills, commands and subagents, but not its `CLAUDE.md`. | `--add-dir=<path>` adds a writable root alongside the workspace under `workspace-write`. Codex's sandbox already allows reads everywhere. A read-only sandbox ignores the flag with a warning, and Bypass makes it moot. |
| Registered mid-session | Relay Runner keeps `permissions.additionalDirectories` in general-tasks' `.claude/settings.local.json` in line with the registry. Claude watches project-local settings and reloads permissions without a restart. (A `--settings` file is not reloaded, so it isn't used for this.) Relay Runner replaces only the entries it recorded in `projects/general-claude-directories.json` under Application Support. Your own keys and directories are kept. The file is excluded through general-tasks' `.git/info/exclude`. | There is no runtime mechanism. Codex 0.163.0 has no add-directory command: `/permissions` only picks a preset, `/cd` moves the session, and the config is not reloaded. Reads of the new project work at once. Writes go through without a prompt when Bypass is on (the default). Under `workspace-write` they go through Codex's own approval prompt until the next session start. Relay Runner does not widen the sandbox to cover them. |
| Removed mid-session | The settings entry is dropped, so Claude stops granting it. A directory given with `--add-dir` at launch stays until the session ends. | The writable root stays until the session ends. |

Claude Code 2.1.326 and later asks before a session uses an added directory it was never started in, and that dialog holds the terminal until someone answers it. Registering a project in Relay Runner is your choice of that folder, so at launch and on registration Relay Runner sets `projects["<path>"].hasTrustDialogAccepted` for each registered project in Claude's user config (`~/.claude.json`, or `.claude.json` under `CLAUDE_CONFIG_DIR`). That is the same record Claude writes when you start it in the folder and trust it there, so the dialog no longer appears and a project session in that folder skips its trust dialog too. The file is rewritten only when a project is not trusted yet, and left alone when it is missing or unreadable.

These are the intentional differences: Codex can't extend write access mid-session, and Claude's `--add-dir` also loads project skills and commands. With **Bypass agent permission prompts** on, neither provider prompts for file access anyway. The grants matter when Bypass is off.

Evidence: Claude Code's [settings](https://code.claude.com/docs/en/settings) ("When edits take effect") and [permissions](https://code.claude.com/docs/en/permissions) ("Working directories") documentation. Codex's TUI slash commands are in `codex-rs/tui/src/slash_command.rs` at `rust-v0.163.0` (commit `83086188ae0614bd882818ff1aa23f3194962012`). The default `shell_environment_policy.ignore_default_excludes = true` keeps `*TOKEN*` variables in Codex shell commands, and the app also forwards `RELAY_PROJECT_SCOPE_TOKENS` to the orchestrator MCP through Codex's per-server `env_vars` allowlist.

### Default research access

Foreground sessions and implementation/review workers can research public sources by default. Codex launches with native `--search`; Claude retains its default built-in WebSearch and WebFetch tools. This read access does not authorize publishing, messages, uploads of private workspace data, or unrelated mutations. The messenger and continuity agent remain intentionally tool-free.

### Research spikes

Spikes always use restricted tools, independently of the foreground session permission setting. Codex may run commands inside its read-only sandbox. The macOS daemon first verifies a direct Git executable with writes and network denied, then supplies it through `$RELAY_SPIKE_GIT` and PATH with optional locks and lazy fetching disabled. Login shells, shell snapshots, profile environment loading, and approval escalation are disabled for these workers. If no Git candidate passes preflight, the daemon records a repair-and-retry failure before worker execution. Xcode/Command Line Tools Git is supported; Homebrew is optional.

Claude spikes expose only `Read`, `Glob`, `Grep`, `WebSearch`, and `WebFetch` in safe mode, with no shell or Git command access and no Git preflight requirement. Codex uses native web search for all public research; its local commands remain in the read-only, network-disabled OS sandbox. There is no shell-download fallback or shell-command permission classifier. Both providers inspect public repositories through commit/raw-file URLs pinned to a full commit SHA and report unavailable native research access explicitly. Immutable snapshot inputs, rejection of denied commands, and daemon-only structured report persistence remain unchanged. See [spike execution](orchestrator.md) for the full contract.

## Session entry points

The supported default is **Start Session** in Workspace. It launches the selected provider inside the embedded terminal, starts the app-owned voice bridge, binds the selected project scope, and keeps the provider's visible terminal output available.

If sign-in is needed, Start Session opens the selected provider's login flow automatically. Complete the browser sign-in or paste the code into the terminal; startup continues after authentication succeeds. Queued voice prompts wait until the provider is ready. Canceling or failing sign-in ends startup with a retry message. The external Terminal.app compatibility route uses the same login behavior.

Onboarding's sign-in step runs the same login command (`claude auth login --claudeai`, or `codex login` limited to ChatGPT) in an embedded terminal on the setup screen. **Open sign-in page** and **Copy link** use the link the command prints, and a click on a link in the terminal opens it too. **Cancel** stops the command and everything it started. When the command exits, onboarding rechecks readiness by itself and continues, or shows why not with **Try again**. Terminal.app opens only if the embedded terminal cannot start.

For a terminal you launched yourself, install Relay Skills from **Settings → General**, then invoke the relay-bridge skill from the active Codex or Claude session. `relay-stop` ends that manual bridge. Directly running `relay-rs bridge` is an implementation path, not a supported user entry point.

### Embedded terminal editing keys

The embedded terminal sends the standard macOS editing keys to Claude Code and Codex itself instead of letting SwiftTerm turn them into AppKit selectors it drops. When the provider has pushed the Kitty keyboard protocol (Codex does; Claude's REPL currently does not) the app sends the Kitty form; otherwise it sends the readline bytes both CLIs accept.

| Key | Action | Without Kitty protocol | With Kitty protocol |
|---|---|---|---|
| Cmd-Left / Cmd-Right | Start / end of line | Ctrl-A / Ctrl-E | `CSI 97;5u` / `CSI 101;5u` |
| Option-Left / Option-Right (either Option key) | Word back / forward | `ESC b` / `ESC f` | `CSI 1;3D` / `CSI 1;3C` |
| Option-Delete | Delete previous word | `ESC DEL` | `CSI 127;3u` |
| Cmd-Delete | Delete to start of line | Ctrl-U | `CSI 117;5u` |
| Fn-Option-Delete | Delete next word | `ESC d` | `CSI 100;3u` |
| Shift-Left / Shift-Right | Select by character | `CSI 1;2D` / `CSI 1;2C` | same |
| Shift-Option-Left / -Right | Select by word | `CSI 1;4D` / `CSI 1;4C` | same |
| Shift-Cmd-Left / -Right | Select to line start / end | `CSI 1;10D` / `CSI 1;10C` | same |

Fn-Delete, Home, End, Cmd-Home/End, Shift-PageUp/PageDown, Backspace, Ctrl-C, copy, paste, find, zoom, and mouse selection keep SwiftTerm's handling. Only the left Option key acts as Meta for other keys, so the right Option key still composes characters.

Neither Claude Code nor Codex selects prompt text on Shift-arrows, so the terminal draws the selection itself. It reads the provider's prompt back from the screen (Claude Code's ruled input box, Codex's `›` prompt), highlights the selected characters, and moves the provider's own cursor to the selection's moving end with plain Left/Right presses. While text is selected:

- Cmd-C copies it.
- Delete or Fn-Delete deletes it, sent as Backspace or Forward Delete presses depending on which end the cursor is at.
- Typing or pasting replaces it.
- Left / Right collapse it to its start or end.
- Any other key, a click, scrolling, resizing, zooming, or a provider redraw of the prompt clears it.

When the prompt cannot be read exactly, the Shift keys fall back to the sequences in the table; for Codex the app drops Shift and sends the plain movement. That happens with a pasted-text or image chip, scrolled-back output, input held for a voice turn, or a provider that does not follow the presses within a second. Delete or typing in the few milliseconds before the provider redraws also clears the selection and goes through as a normal key.

## Shared behavior

Both providers use the same:

- onboarding and macOS permission ownership;
- registered-project selection and explicit scope token;
- local Parakeet and Kokoro speech path;
- embedded Terminal and external Terminal.app compatibility route;
- Relay Actions, Relay Vision, and ActionGlow behavior;
- ticket schema, worker lifecycle, verification-blocked state, review, and queue progression;
- public messenger context and raw-transcript exclusion.

Intentional differences are limited to executable discovery, authentication, model catalogs, launch flags, provider-native hooks or event streams, and account limitations. Shared changes should be tested with both providers or record the exact external parity check that remains.
