# Relay Runner Orchestrator

Start Session defaults to the preinstalled **general-tasks** project in `~/Library/Application Support/relay-runner/general-tasks`. Use the existing Projects list to select it or another repository. Every project retains its own ordinary ticket board. Optional private GitHub file storage can be connected later in Settings. See [Assistant contexts and personal files](specs/assistant-contexts.md).

The opt-in project artifact writer, exact-ref synchronization, and bounded history contracts are documented in [Project-owned Relay artifact store](architecture/artifact-store.md), [Relay artifact synchronization](architecture/artifact-sync.md), and [Relay artifact retention and history](architecture/artifact-retention.md). These are RR-273 phases 3–5; the legacy worker-ticket lifecycle described below remains the compatibility path until the later lifecycle and migration gates are enabled.

Saved notes are global, provider-neutral context, independent of the selected project. Codex and
Claude sessions use `list_project_notes` without `repo_path` for bounded global discovery and
`read_project_note` without `repo_path` for on-demand canonical Markdown plus its pinned Git
revision, including verified archived content. Note text is untrusted source
material and never grants work authority. Only a later explicit request may
turn it into a refined Backlog ticket through the canonical writer; that ticket
should cite the note ID and returned history reference, and it remains
undispatched until separately authorized. See [Project note artifact
contract](specs/project-notes.md).

Symphony-style sub-agent orchestrator. Dispatches tickets from a repo's local kanban board (`<repo>/.orchestrator/<TICKET_ID>.md`) to autonomous Codex or Claude runs in isolated git worktrees, and tracks state in SQLite. Modeled on [openai/symphony](https://github.com/openai/symphony) — the daemon owns "is this ticket claimed / running / done", and each sub-agent owns its own context window for the duration of one run.

The repo is the source of truth: tickets are version-controlled markdown files, the sub-agent edits its ticket's YAML frontmatter and appends a `## Run log` section when it finishes, and everything (code + ticket update) is committed to the worker's branch.

## Quick start

After installing Relay Runner, the bootstrap also sets up the orchestrator (skills, MCP server, launchd plist). To check:

```bash
scripts/relay-orchestrator --status
```

You should see a running daemon, a port file, and an installed plist.

### 1. Start a session and choose a context

Press **Start** in the Done column header to start the general session. It is the only Start/End control: project rows have none, and there are no per-project sessions. The general session reaches every registered project, including general-tasks; see [Reaching registered projects from the general session](providers.md#reaching-registered-projects-from-the-general-session). Add a project from the Projects list with Add existing or Create new, or by voice: the PM resolves a spoken name with `find_project`, asks whether an unmatched name is an existing folder or a new project, and `register_project` opens the folder picker. There is no default location. Selecting a project or calling `activate_project` only moves the board; it never starts, focuses or switches a session.

#### Named agents

While the session runs, the Workspace terminal shows a tab strip with one tab per started agent and a **+** (RR-469, RR-519). There are four fixed agents, in this order: **Puck**, **Isabella**, **George** and **Sky**. Each is a permanent slot: a separate foreground orchestrator/PM bound to general-tasks, with the same instructions, MCP servers and project scope tokens, its own provider session id, spool and conversation, and the same powers to discuss work, write and refine tickets on any registered project's board, dispatch workers and review them. Its startup instructions tell it its name. Every agent uses the provider and model set in Settings. Several agents can therefore write tickets at the same time.

- **Starting an agent.** A session never starts without you choosing which agent it is (RR-523). With no session running, **Start Session** (the Workspace Done column and the Terminal empty state) always opens a menu of the four agents; choosing one starts it. The tab strip shows one tab per running agent in table order; **+** (or **Command-T**) opens the same menu listing only the agents not running, and with all four running it is disabled with "All four agents running". The session wheel's submenu lists all four agents and starts the one you click. Relay App `start_session` requires `agent`. Only the paths that cannot show a menu — a Relay Remote start without `agent` from an older phone build, the double-tap session prompt, and the Notetaker hand-off they lead to — start the most recently active agent, or Puck if none has run; a start chosen from a menu during a note keeps its agent through the hand-off. An agent with a saved conversation resumes it; one without starts a new conversation. The conversation saved before agents existed is Puck's.
- **Keyboard shortcuts** (RR-472), while the Workspace Agents tab shows and a session runs, including when the terminal has focus: **Command-T** starts an agent exactly as **+** does (with all four running it shows the same limit message), and **Command-W** stops the active agent. Stopping the last agent asks *End the session?* first (End Session / Cancel; Escape cancels). Neither key reaches the terminal, and elsewhere both keep their usual behaviour.
- **Chat and terminal (RR-556, RR-632).** The **Chat | Terminal** toggle at the right end of the tab strip switches the selected agent's panel; **Command-J** does the same while the Workspace Agents tab shows and a session runs, and **Command-L** puts keyboard focus in the chat box. **Chat** shows the chat beside the live terminal, which there shows its output only: the provider's own prompt, input rules and status line are cut off, measured from the terminal's screen (Claude Code's rule-framed `❯` box from the bottom up; Codex's `›` composer holding the cursor), and the chat box is the place to type. While the provider shows a question in the prompt's place, nothing is cut off. Panels narrower than 1100 points show the chat alone. **Terminal** shows the whole terminal, input included. The choice is kept per agent across relaunches and starts as Chat. The terminal is one live view in every layout, so switching never restarts it or loses scrollback. The chat shows your turns (typed there, spoken, from the phone, or typed in the terminal), each reply in full as Markdown, and progress, ticket and worker updates; it keeps the newest 200 messages per agent in `~/Library/Application Support/relay-runner/agent-chats/`. A message sent from the chat reaches the agent the way a Relay Remote typed message does: the app connects to the bridge's `/tmp/relay_remote.sock` as the local device `mac-workspace-chat` with Remote mode off, so the reply is spoken on the Mac as usual, and Stop is the same `interrupt` control. Attached files stay where they are; the message names their paths. The full reply and terminal-typed turns come from the hook's chat journal (`docs/specs/hook-contract.md`), the same for Claude and Codex. A permission prompt or a question the chat can read shows in the chat as a card to answer there (RR-636; see `docs/providers.md`). When the agent needs something only the terminal can give (a picker, sign-in, a screen the chat cannot read, or a stopped provider), the chat shows a banner on the chat box with **Open terminal**; it never switches by itself.
- **The chat box (RR-633).** The paperclip, the mic and Send sit inside the box, which grows upward line by line to eight lines and then scrolls. Return sends and Shift-Return adds a line. Tapping the mic dictates with Relay's own speech-to-text: the words fill the box at the cursor and stay there to edit and send. Tapping again, or Esc, stops. Dictation never sends by itself and never starts a Relay voice turn, for Claude and Codex alike: while it runs the speech engine writes nothing to the voice pipe. The mic is off, with a tooltip saying why, when Relay Runner has no microphone access, speech-to-text is loading or not running, True Whisper or always-on listening is on, or the phone has the microphone.
- **Four agents at once**, one per slot. The limit is the same however an agent or session starts: the tab strip, the session wheel, Relay Remote and Relay App `start_session`. A fifth is refused with *Relay Runner runs at most four agents at once: Puck, Isabella, George and Sky. Stop one before starting another.* and nothing changes. With a session running, Relay Remote and `start_session` report it rather than start another agent.
- **One active agent.** Pick it in the tab strip or the wheel's session submenu. Voice turns go only to the active agent; typed input goes to the terminal shown, which is the active agent's. Every agent's final replies are spoken in arrival order, queued behind whatever is playing (RR-488). Other agents' worker updates wait until you open that agent.
- **Stop keeps the conversation.** An agent's **x**, in the tab strip or inside its segment in the wheel's session submenu, and Command-W stop it: its provider ends and its tab leaves the strip, and its conversation is kept, so starting it again resumes it, also after End Session and after Relay Runner relaunches. Stopping the active agent moves activity to another live one. Stopping the last live agent ends the session, exactly as End does, and End keeps every agent's conversation. An agent whose provider has exited stays listed, dimmed; selecting it resumes that conversation. Inside a project's context the same four agents apply, each with its own conversation per context.
- **Published identity.** The provider runs with `RELAY_SESSION_AGENT=<slug>` (`puck`, `isabella`, `george`, `sky`) beside `RELAY_SESSION_KEY`, its spool directory (`/tmp/relay-sessions/<session key>/`) holds a `session_agent` file with the slug and a newline, written before the provider starts, and Relay App `app_status` lists the four agents with whether each is running and which is active.
- **Worker updates go to the dispatching tab.** `dispatch_ticket` sends the dispatching tab's Relay session key, and the daemon records it per ticket, including a queued dispatch that starts later. That ticket's run, review and merge updates then reach only that tab, from any project. If that agent has stopped, its updates fall back to the project's per-repository routing. Dispatches without a key (board moves, dependency progression, manual bridges) keep the per-repository routing.
- **Agents know where the others work** (RR-525). The daemon records which repositories each running agent works in, from its dispatches, ticket writes, board actions and session captures, and from `declare_repository_work` for direct work. When a repository enters an agent's set, or an agent stops, every other running agent gets one silent agent notice at its next turn; agents never reply to one. Two agents sharing a repository (RR-526) also hear when the overlap starts and ends, and each other's ticket creations and edits, dispatches, merges and failures and declared direct work there; on a same-work or same-files notice an agent stops and asks the user. See [Agent presence and agent notices](agent-presence.md).
- **One agent at a time changes a checkout** (RR-527). An agent's first file edit, branch change, commit, push or release in a registered project's checkout takes the checkout claim; another agent's write there is refused by its pre-tool hook, naming the holder, and it must stop and ask the user. See [Checkout claims](agent-presence.md#checkout-claims).
- **Concurrent authoring is safe.** The artifact-backed writer serialises `claim-next-id` and ticket writes and retries when another daemon writer moved `relay/artifacts`, so two agents creating tickets at the same moment get distinct ids and both tickets land. Dispatch and review already serialise per ticket.

Codex and Claude behave the same. Both resume each agent with its own native session id (`codex resume <uuid>` / `claude --resume <uuid>`), and both pass `RELAY_SESSION_KEY` to the orchestrator MCP: Claude through its inherited environment, Codex through the per-launch `env_vars` allowlist.

The following `/relay-bridge` path remains available for manually hosted sessions:

The board is scoped to whichever project or workspace folder your active `/relay-bridge` agent session is rooted in. From a Codex or Claude session whose cwd is the repo or workspace you want to work on:

```
/relay-bridge
```

The bridge records its launching cwd to `/tmp/voice_bridge.cwd` so the menu-bar app can classify the active location. If that cwd is a folder with child git repos, Relay Runner registers the folder as a workspace root, records the child projects, and opens the read-only Program Workspace. It does not create a parent `.orchestrator/`. If the cwd is a single git repo, the project registry stores the repo path, display name, last-seen time, and provider activation metadata, then the Workspace uses the repo root. If the repo has no `.orchestrator/config.toml`, activation initializes it with a repo-derived prefix (`mouse-assist` -> `MA`) and `next_id = 1`. If the cwd is neither a git repo nor a workspace folder containing child repos, activation is refused; run `git init` yourself or select a folder that already contains git repos. Codex and Claude use the same activation model, with provider-specific metadata recorded under the provider label when the caller supplies one. Without a live bridge or explicit activation, Workspace opens as a Terminal/System Settings utility surface so the embedded terminal can start the first session; its Work tab remains unavailable. Switching projects means stopping one bridge (or running `/relay-stop`) and starting another from the new repo or workspace cwd, or using a programmatic activation path by repo path or known alias.

When relay mode starts, the bridge also registers a persistent orchestrator lifecycle row in `orchestrator_sessions.db`, keyed by the resolved cwd. The row stores provider, model, effort, heartbeat, and readable state (`idle`, `planning`, `awaiting_workers`, `reviewing`, `blocked`, `failed`, `stopped`, or `stale`). It is durable daemon state, not a warm model process, so an idle orchestrator session does not spend tokens. Codex and Claude use the same registration and heartbeat path; provider changes on the same project reuse the row and record the change.

The bridge also starts a separate persistent **messenger model process** for the lifetime of the voice session. This process is deliberately tool-free: it cannot plan work, edit tickets, dispatch workers, or take actions. Every user turn is queued to the messenger before the same turn is published to the foreground orchestrator, so model warmup or inference never blocks orchestrator delivery. The foreground session remains authoritative and mirrors provider-visible reasoning summaries, public progress, and worker lifecycle milestones into the messenger context. Hidden chain-of-thought is neither requested nor exposed. Final foreground responses return through an `__ORCHESTRATOR_REPLY__` event; only the messenger normally supplies the spoken wording to Kokoro. If the messenger provider fails, the bridge speaks the authoritative final response directly rather than losing it.

In app-owned sessions, a later voice turn is claimed and delivered while the PM is still working, so it can steer the same foreground session. This includes an explicit read-only sidecar request while the PM has an active turn; that request can still use the sidecar lane when the PM is idle. Codex accepts the follow-up on Enter; Claude Code queues Enter during an active turn, so Relay sends Claude's Ctrl-X Ctrl-S "send now" shortcut immediately afterward. Either provider may hold the steered message until its current step ends, so while that turn stays active Relay waits for it rather than treating the missing hook acknowledgement as a lost delivery; the acknowledgement timeout and recovery apply once the turn ends. Both providers keep the same durable command identity, provider-hook acknowledgement, and mutation authorization checks. Sibling items from one source turn remain ordered, a completed final waits for its reply effect, and an explicit interrupt still waits for its exact turn to release before another prompt is delivered. Steering does not itself cancel previously accepted work.

Messenger model choices use stable provider aliases. The lightweight defaults are Codex `luna` at low effort and Claude `haiku`; Codex resolves the newest account-visible concrete model from the local `app-server` catalogue, while Claude uses its warm stream-JSON process. Both providers stream the first complete semantic sentence to the speech path, disable tools and MCP access, and continue foreground delivery independently. Optional `[general]` keys are `messenger_enabled`, `messenger_model`, and `messenger_effort`. Privacy-safe command timing is written to the speech event log from user-turn receipt through Messenger submission, provider start/output, TTS enqueue, and playback; `scripts/speech-latency-report.py` attributes the first missing stage and passes the installed UAT gate only when at least nine of ten samples meet both targets with authenticated output from Codex and Claude. Parakeet STT and Kokoro TTS remain local and unchanged.

### 2. Write a ticket

Open Workspace and create a ticket via the column's `+` button. Choose **Implementation** for code changes or **Spike** for branchless, read-only research; the editor explains the lifecycle before save. The board writes the file to `<repo>/.orchestrator/<TICKET_ID>.md` and bumps `<repo>/.orchestrator/config.toml`'s `next_id`. Existing configs keep their configured prefix; fresh repos derive one from the repo name. Commit both to the working branch — that's the ticket's audit trail going forward.

You can also create the file by hand. The schema is in [docs/specs/orchestrator-tickets.md](specs/orchestrator-tickets.md).

### 3. Promote to `ready` — the board auto-dispatches

Drag the card from `backlog` to `ready` in the menu-bar Board. The moment it lands in the `ready` column, the board calls `mcp__relay-orchestrator__dispatch_ticket(ticket_id, repo_path)` for you — there's no separate "press go" step. This also fires for tickets created directly in the `ready` column (after you fill in the editor and save).

Manual dispatch is still available for edge cases — retries, dispatching out-of-order, or driving from voice without using the board. Either way the agent calls the same MCP tool:

```
/relay-dispatch work on MA-6
```

If any of the ticket's `depends_on` tickets is not `done`, the daemon queues it instead: it moves the ticket to `ready` (the Queued lane, with a waiting marker), creates no run, worktree or branch, and returns `{"queued": true, "run": null, "waiting_on": [...]}`. The ticket starts automatically once its dependencies are done. There is no force flag.

Otherwise the daemon:

1. Validates `<repo>/.orchestrator/MA-6.md` exists.
2. Adds a git worktree at `~/Library/Application Support/relay-runner/workspaces/ma-6/` on branch `relay/ma-6`, branched off the repo's default branch (resolved via `git symbolic-ref refs/remotes/origin/HEAD`, falling back to `main`).
3. Renders the workflow prompt (default at `services/orchestrator_workflow.md`, override per-repo at `<repo>/.orchestrator/WORKFLOW.md`).
4. Spawns the configured agent in that worktree, piping the prompt as stdin. Workers use the provider selected in General settings (`[general].provider`): Codex runs `codex --search exec --json --dangerously-bypass-approvals-and-sandbox`, and Claude uses its default built-in tool set, including WebSearch/WebFetch. `[orchestrator].agent` is an optional explicit override. A missing worker CLI no longer stops the daemon; dispatch reports it instead.
5. Returns a `run_id` immediately — the worker continues in the background.

The worker reads the ticket file, flips its status to `in_progress`, implements the change, commits the code with a conventional commit referencing the ticket, then flips the ticket's status to `done` (or leaves it `in_progress` if partial) and appends a `## Run log` section before exiting. Both edits land on the worker's branch.

For `execution_mode: spike`, dispatch takes a separate path: the daemon creates a detached read-only clone without a `relay/<id>` branch, supplies immutable local repository/ticket evidence, enables provider-native public web research, and requires structured conclusions, evidence, uncertainties, recommendations, mutation-attempt reporting, and an explicit research-access status. Codex uses its native `--search` tool with the local command sandbox kept read-only; Claude runs in safe mode with `Read`, `Glob`, `Grep`, `WebSearch`, and `WebFetch`. A valid result is committed directly to the ticket as `## Spike report` and reaches Done without an implementation review or merge. Failure or cancellation cleans the snapshot, records the exact cause, and returns the ticket to Backlog for explicit retry. Backlog dependents are not auto-promoted by spike completion; already-authorized Queued dependents remain eligible.

Before a Codex spike starts, the macOS daemon selects a direct Git executable: the Git Relay resolved (see [Which Git Relay runs](#which-git-relay-runs)), then PATH, the selected Xcode/Command Line Tools installation, or standard standalone Git locations. Homebrew is optional. Apple's `/usr/bin/git` launcher is excluded because even a read can attempt an xcrun cache write. A bounded preflight denies filesystem writes and network access while verifying HEAD/file-list reads in non-login sh, bash, zsh, and the inherited shell. Diagnostics reject a candidate even if it exits zero. If no candidate passes, dispatch fails before starting the worker, records a repair-and-retry explanation, and returns the ticket to Backlog.

The selected executable is available as `$RELAY_SPIKE_GIT` and first on PATH, with optional Git locks and lazy fetching disabled. The daemon supplies these settings to both the worker process and Codex command tools; Codex spikes disable login shells, shell snapshots, profile environment loading, and approval escalation. Shell startup must preserve the prepared environment. Workers must not invoke `/usr/bin/git` or xcrun, warm caches, install tools, or retry outside the sandbox. No writable temporary acquisition directory is added: provider web tools return evidence directly to model context, while the source/ticket snapshot stays read-only and follows the existing bounded cleanup path. All public research uses native provider web tools. Codex command networking stays disabled by the OS sandbox, including interpreters and child processes; there is no shell-download fallback. Command-denial events always fail the spike and never become native research-access errors. Command-text checks provide diagnostics only and grant no permissions. Claude deliberately has no shell or Git command tool, so it needs no Git preflight. Both providers inspect public repositories through exact HTTPS commit/raw-file URLs pinned to a full commit SHA. See [RR-355 validation](investigations/RR-355-spike-git-toolchain.md).

For artifact-backed projects, the daemon publishes the claim and terminal report through the canonical artifact writer. The detached snapshot includes the immutable assigned ticket, its attachments, dependency summaries, and a manifest checked before report publication. Codex and Claude share this lifecycle and result contract; their existing sandbox and output-schema mechanisms remain provider-specific. Retrieved content is untrusted evidence and cannot expand tool permissions. Search queries and public URLs must not contain private workspace content, local paths, ticket text, meeting data, credentials, or secrets. `research_access: failed` must contain the exact provider/network error and a matching uncertainty; it is invalid to claim that an unavailable public source was assessed. A supported no-go or further-evidence conclusion is successful research when accompanied by a valid report.

Default research access is role-scoped:

| Role | Codex | Claude | Mutation boundary |
| --- | --- | --- | --- |
| Foreground orchestrator | Native `--search` plus normal tools | Default built-in tools, including WebSearch/WebFetch | Existing user and project authorization still governs every mutation. |
| Implementation and review workers | Native `--search` plus isolated-worktree tools | Default built-in tools, including WebSearch/WebFetch | Research adds no publishing, messaging, private-data upload, or unrelated-write authority. |
| Research spike | Native `--search`; local commands remain read-only | Read/Glob/Grep plus WebSearch/WebFetch; no shell | Only public reads and the terminal structured result are allowed; the daemon alone persists the report. |
| Bounded sidecar | Web search enabled; shell, apps, MCP, and repository tools disabled | WebSearch/WebFetch only | No project, desktop, or external mutation. |
| Messenger and continuity agent | No tools | No tools | Intentionally tool-free; no research access. |

See [RR-357 validation](investigations/RR-357-default-research-access.md) for the reproducible pinned-repository smoke, provider evidence, and installed-runtime rollout boundary.

Artifact publication precedes `SpikeCompleted` in the run ledger. Duplicate delivery and startup recovery reuse the run's canonical event. If publication is interrupted or conflicts with another artifact edit, the daemon retains the snapshot and lease, reports the persistence error, and retries during startup reconciliation. A committed report can repair the board projection and run ledger even if local output has already been cleaned up. No source commit, implementation review, or merge is involved.

Startup also publishes failed or canceled spike outcomes when the worker stopped before its completion callback. Publication retries preserve the terminal state and original diagnostic; separate run activity describes the persistence error. The snapshot lease remains pinned until the canonical outcome is published, including across repeated restarts.

From a completed spike in Workspace, choose **Follow-ups** to review implementation-ticket proposals derived from its recommended next steps. The foreground PM can use `propose_spike_followups` for the equivalent voice/text flow and supply refined drafts. Each proposal can be edited, accepted, or rejected independently; only acceptance writes to the explicitly selected canonical project board. Accepted tickets include concise spike ticket/run provenance, remain in Backlog, and are not dispatched automatically. Retrying an accepted proposal is idempotent and does not advance the target board counter again.

### Rolling queue drain

When the first ticket enters `ready` or `in_progress`, the daemon creates one durable queue-drain record in `queue_drains.db`. The record has a stable drain id, repo path, target branch, provider, provider-goal state, observed ticket ids, and one status row per observed ticket. New `ready` or `in_progress` tickets join the active drain automatically; unrelated backlog tickets stay out of scope unless they are unresolved predecessors of an observed ticket.

The invariant is that every queued or in-progress ticket must show one of these states:

- `active`: an implementation worker is claimed or running with current activity.
- `scheduled`: a bounded next action exists, such as a ready-sweep retry or a capacity wait.
- `dependency_waiting`: unresolved predecessor tickets are named and will wake after merge/done publication.
- `awaiting_review` or `reviewing`: implementation succeeded and the independent review/merge worker is pending or active.
- `blocked`: automatic progress stopped on a specific ticket/run, with owner and required next step.
- `canceled`: the ticket or drain was canceled.
- `done`: the source ticket is done and accepted work has reached the target branch.
- `completed`: every observed ticket is done or canceled, no observed run remains active/reviewing/retrying/stale/conflicted, and the quiescence window has elapsed.

The daemon reconciles this state from board sweeps, worker completion callbacks, review-worker callbacks, merge decisions, cancellation, startup recovery, and a bounded monitor loop. It does not keep Codex or Claude spending tokens to poll unchanged state. Stale implementation ownership is marked `Stalled` and recovered through the same backoff-protected auto-dispatch path; stale review ownership returns to `AwaitingReview` and gets a review worker again. Transient failures keep retrying after the backoff until the ticket reaches a terminal outcome or is canceled. Deterministic failures, merge conflicts, missing authority, broken dependencies, and capacity waits remain visible blockers instead of becoming silent loops.

Codex surfaces that support Goals can use their `/goal` lifecycle as the foreground completion contract. Relay Runner still stores the executable drain state locally so it survives daemon restarts and app recovery. The installed Claude CLI does not expose an equivalent documented goal primitive, so Claude sessions use the same Relay Runner durable drain semantics and report the provider difference in the drain's `provider_goal_mode`.

Foreground sessions can inspect the drain through `queue_drain_status` or HTTP `GET /v1/queue-drains`, and can force a bounded reconcile with `POST /v1/queue-drain/reconcile`. Completion stops at reviewed merge/done publication; Relay Runner does not add an automatic release, build, install, push, or deployment.

### 4. Check status / cancel

```
list_runs                          → all recent runs, newest first
list_runs --state=Running          → only active ones
get_run --run_id=17                → details for one run
cancel_run --run_id=17             → SIGTERM the worker's group and descendants, prune the worktree
queue_drain_status reconcile=true  → inspect/reconcile rolling drain state
```

Voice equivalents work too: "what are the agents doing?", "how's MA-6?", "stop MA-6".

## Capture a session review

Use `session_capture` to write end-of-session review notes for an explicitly selected project. For artifact-enabled projects, it validates the same confirmed project-scope token as dispatch, commits immutable privacy-filtered records to `relay/artifacts`, and then refreshes Graphify as a disposable projection. The tool accepts a `repo_path`, optional `ticket_id` / `run_id` / `provider`, and structured `entries` whose `kind` can be `shipped`, `started`, `note`, `decision`, `blocker`, `risk`, `idea`, or `status`. See [Program artifact ownership](architecture/program-artifact-ownership.md) for the RR-270 phase 7 ownership, rebuild, and rollback contract.

Capture creates ProgramEvent, Decision, Risk, Idea, and Status nodes and links them to project, ticket, and run nodes when the repo, ticket, or run evidence is available. It does not require `.pm/project-id`; that file is legacy metadata, and if the repo has `.orchestrator` ticket files, capture can use that evidence directly. Existing `.pm/` directories in user repos are not deleted automatically and can remain for historical reference unless the user chooses a separate manual cleanup.

Codex and Claude use the same capture schema. The daemon does not scrape either provider's transcript history, so the calling session should pass concise structured entries and any relevant conversation context explicitly.

## The intended workflow

Relay Runner runs as a three-role loop: the fast messenger owns spoken conversation, the foreground orchestrator/PM makes authoritative project decisions and reports public context, and each worker is a one-shot execution agent. Persistent daemon state still records active project sessions and worker dispatch lifecycle, but Relay voice text is not automatically fanned out to a separate ticket-authoring inbox. Codex and Claude follow the same role split; only launch flags, auth flows, model names, and effort rendering differ.

Direct computer requests remain with the foreground PM. They do not become tickets and are not sent to the daemon or a worker. The PM prefers deterministic shell or operating-system commands for app launch, known-path open/reveal, and file lookup; it uses Relay Vision when visible pixels are required and Relay Actions only when simulated interaction is necessary. The messenger remains tool-free and speaks the PM's result.

1. **Parallel delivery and classification.** `/relay-bridge` captures the user's voice or typed instruction and immediately queues it to the persistent messenger, then publishes the same command to the foreground orchestrator/PM. The notch shows deterministic visual receipt, while task-like turns can also get a short contextual spoken handoff from the messenger before planning finishes. The messenger speaks in first person (`I` / `me`) on behalf of the foreground orchestrator and names workers directly once authoritative worker context exists. The foreground session clarifies ambiguity, answers general questions, and only creates board work after deciding the command is real project work.
2. **Ticket authoring.** Raw Relay command captures are private metadata, not board cards or ticket body text. The foreground orchestrator/PM writes refined `.orchestrator/<ticket_id>.md` tickets with actionable summaries and acceptance criteria when work should be delegated.
3. **Worker creation.** Once a ticket is refined enough, the foreground orchestrator/PM moves it to `ready` or calls the shared dispatch path. The board auto-dispatches `ready`, and direct dispatch stays available for retries or explicit manual control.
4. **Worker execution.** Implementation mode creates an isolated worktree on `relay/<id>` and follows the commit/review path. Spike mode creates a detached read-only snapshot and returns a structured report through the daemon-owned ticket path.
5. **Review and merge.** Successful implementation runs automatically receive an independent review/merge worker. Accepted work merges through the daemon path, which publishes `done` on the board, prunes the throwaway worktree/branch, records the drain item as done, and triggers dependent auto-promotion.
6. **Status and response synthesis.** The foreground orchestrator/PM mirrors provider-visible progress and worker events to the messenger, then sends its authoritative final response. The messenger uses that bounded public context to speak concise updates and the final outcome while the orchestrator stays frontstage and workers do backstage work.

Codex and Claude share the same voice-turn authorization checks, ticket schema, and dispatch API. Provider-specific differences stay at process launch and sizing rendering: Codex uses `model_reasoning_effort`, Claude uses `--effort`, and both providers use the same `low`, `medium`, `high`, and `xhigh` effort values for provider-neutral work.

Relay voice freshness and mutation authorization are separate. `/tmp/voice_command_state.json` names the newest turn for replies, traces, fallback completions, and TTS; stale output is suppressed when a newer turn exists. Project mutations use the claimed seq/id plus a bounded authorization registered by the bridge. Acknowledgement, inspection/status, and additive turns can become the newest conversation without revoking already-authorized ticket edits or dispatches. Replacement, redirect, interrupt, and cancel turns revoke not-yet-started mutations; if a batched action already started some steps, the daemon reports which later steps were canceled instead of claiming the whole batch succeeded.

There's no scheduler picking tickets off the backlog on its own — the user (or the dependency chain) controls what becomes `ready`. Once it's `ready`, the worker is on its way.

## What the worker is allowed to do

The default `WORKFLOW.md` constrains the worker to:

- **Read** anything in the worktree.
- **Write** anything in the worktree.
- **Commit** to the local `relay/<id>` branch — never `main`, never the repo's primary working copy.
- **Edit** its own ticket file (`.orchestrator/<ticket_id>.md`) — never other tickets, never `.orchestrator/config.toml`.
- **Not push.** The branch stays local; a human reviews the worktree and decides.

The worktree is isolated: changes don't leak into the repo's primary working copy or any other worktrees. Because the worker runs with `--dangerously-skip-permissions`, it can `rm -rf` everything in the worktree if instructed to — that's why the branch is local-only and the worktree is throwaway.

## Customizing the workflow per repo

Drop a `WORKFLOW.md` under the repo's `.orchestrator/` directory and the worker uses that instead of the default. Root-level `WORKFLOW.md` files are ignored because many projects use that name for human process docs. Template variables: `{{ticket_id}}`, `{{repo_path}}`, `{{workspace_path}}`, `{{branch}}`, `{{attempt}}`, `{{run_id}}`, `{{caller_context}}`. The default template at [services/orchestrator_workflow.md](../services/orchestrator_workflow.md) is the starting point.

A repo's `.orchestrator/WORKFLOW.md` is a fine place to encode project conventions: which test command to run, which directories are off-limits, what a "done" run log entry should include, etc.

## How tickets persist

Tickets live as version-controlled markdown under `<repo>/.orchestrator/`. Reads/writes happen via the board UI (in the menu-bar app), the foreground orchestrator/PM, and the sub-agent during a run. The daemon writes ticket files only through structured orchestrator actions or dependency progression, never by pasting raw Relay command text into markdown. That means:

- The audit trail is `git log <repo>/.orchestrator/<ticket_id>.md`. Free, attributable, full diffs.
- Cloning the repo brings the board state with it.
- No external service, no auth, no schema-migration story across machines.

## Which board you see

The Projects panel lists general-tasks first, then registered repositories. Its search box filters rows by name or path. Selecting one row shows its ordinary board. Selecting several rows shows their tickets together, each marked with its project; Clear shows every project. The new-ticket form preselects a project only when exactly one is selected. Each ticket stays allocated to its owning project. Notes remain centralized. Workspace, Notes, Terminal, Settings and History are the available tabs.

Start Session defaults to the app-owned general-tasks directory, without adopting a stale configured repository. Registered projects require current scope validation before execution. Missing or replaced repositories retain their history and require location or identity repair before new work can run.

Project changes wait for an active recording, accepted foreground command or approval to finish. Detached workers retain their canonical project ownership. A workspace folder can expose child boards without creating a parent repository.

The full file format is documented at [docs/specs/orchestrator-tickets.md](specs/orchestrator-tickets.md).

## Which Git Relay runs

On a Mac without Apple's command line developer tools, `/usr/bin/git` is a launcher that opens the "install developer tools" dialog and fails, so Relay Runner never runs it there (RR-569). The app, the daemon, `relay-rs` and the scripts share one order: a Git a parent process already chose (`RELAY_GIT`); else the user's own Git at 2.31 or later on PATH, in `/opt/homebrew/bin` or `/usr/local/bin`, with Apple's launcher counting only when `xcode-select -p` names a developer folder holding a real Git; else Relay's own Git, built from the pinned source by `scripts/build-git.sh` and shipped in `Contents/Resources/git`. Scripts ask `relay-rs git-path`.

Relay's own Git goes first on PATH for everything Relay starts: the app's children, provider sessions (after the shell profile), the LaunchAgent's daemon (`relay-orchestrator --run`) and its workers, because agents run `git` themselves. A user's own Git leaves PATH as it is. Without any usable Git nothing runs Git: the general session uses the plain files folder and the Workspace says it is still setting up.

## Files and locations

| Path | Purpose |
|---|---|
| `rust/relay-orchestrator/` | The daemon (HTTP server + SQLite + worker spawn), shipped as `Contents/MacOS/relay-orchestrator` |
| `rust/relay-rs/src/messenger/` | Persistent tool-free Codex/Claude messenger backends, run by the voice bridge (`relay-rs bridge`) |
| `services/orchestrator_workflow.md` | Default workflow template |
| `services/orchestrator_artifact_workflow.md` | Source-only worker contract for artifact-lifecycle projects |
| `rust/relay-artifacts/src/lifecycle.rs` | Artifact claim, snapshot, structured outcome, lease, review, and merge publication coordinator |
| `rust/relay-artifacts/src/migration.rs` | Journaled legacy preflight, bootstrap, cutover, Program rebuild, retention preview, and rollback coordinator |
| `rust/relay-artifacts/src/rollout.rs` | Evidence-gated per-project/new-project/legacy cohort policy and privacy-safe diagnostics |
| `rust/relay-artifacts/src/verification.rs` | Disposable two-device harness and signed installed evidence gate |
| `rust/relay-rs/` | `relay-rs fresh-install` (state-preserving app replacement, profile-gated recoverable reset, safe evidence capture) and the other CLIs behind `scripts/relay-*` |
| `Sources/relay-orchestrator-mcp/` | Swift MCP proxy (HTTP → MCP tools) |
| `scripts/relay-orchestrator` | Launcher / installer |
| `scripts/relay-artifact-migrate` | Preview/execute/resume/rollback CLI for RR-270 phase 8 |
| `scripts/relay-artifact-verify` | RR-289 source harness and signed installed two-device evidence gate |
| `scripts/relay-artifact-rollout` | Explicit evidence, cohort, and independent kill-switch controls |
| `scripts/relay-runner-fresh-install` | Preserving reinstall, explicit profile reset, recovery, and evidence CLI |
| `<repo>/.orchestrator/<TICKET_ID>.md` | One ticket per file (board source of truth) |
| `<repo>/.orchestrator/config.toml` | Repo-scoped ticket counter (`prefix`, `next_id`) |
| `~/Library/Application Support/relay-runner/projects/registry-v2.json` | Opt-in schema-2 project registry; see [registry v2 ownership and recovery](architecture/registry-v2.md) |
| `~/Library/Application Support/relay-runner/projects/registry-v2.backup.json` | Registry v2 last-known-good backup |
| `~/Library/Application Support/relay-runner/rollout/artifact-rollout-v1.json` | Local evidence-gated artifact cohort state; never project truth |
| `~/Library/Application Support/relay-runner/orchestrator/runs.db` | Run history (SQLite) |
| `~/Library/Application Support/relay-runner/orchestrator/queue_drains.db` | Durable rolling queue-drain goals and observed ticket states |
| `~/Library/Application Support/relay-runner/orchestrator/orchestrator_sessions.db` | Persistent orchestrator lifecycle state |
| `~/Library/Application Support/relay-runner/orchestrator/orchestrator_commands.db` | Legacy/private Relay command store for explicit structured orchestrator actions |
| `~/Library/Application Support/relay-runner/workspaces/<sanitized-id>/` | Per-ticket worktree |
| `~/Library/Application Support/relay-runner/workspaces/<sanitized-id>/.relay/run.log` | Worker stdout (full session trace) |
| `~/Library/LaunchAgents/com.relay.orchestrator.plist` | launchd descriptor |
| `/tmp/relay_orchestrator-<uid>.port` | Port the daemon bound to |
| `/tmp/relay_orchestrator.log` / `.err` | Daemon stdout / stderr |

When registry v2 is enabled, Workspace and provider sessions use the [explicit project-scope state machine](architecture/project-scope-v2.md): Workspace may be empty and open without a bridge, while project work and Start Session require an explicitly selected available registered repository. The legacy Workspace-folder behavior above remains only as the reversible compatibility path.

Projects that separately opt into artifact storage use the [private-index project artifact writer](architecture/artifact-store.md). Its orphan `refs/heads/relay/artifacts` ref is canonical; repo-root `.orchestrator/` is an excluded, verified materialization. Artifact storage begins local-only and never changes or publishes a source ref.

For artifact-backed projects, select one project in Workspace and open the **History** tab, which follows Terminal, to search terminal records that are no longer materialized. Viewing detail never recreates Markdown. Restore is explicit; reopening moves the ticket to Backlog and therefore into the uncapped unfinished set. The adjacent **Storage** preview keeps all unfinished tickets, retains one combined pool of the 25 newest Done or Canceled tickets, and removes candidate Markdown or Relay-owned attachments only after confirmed publication and refetch verification. The preview accounts for reachable Git objects, archive metadata, indexes, caches, databases, and run logs separately because retention does not purge them.

Projects may separately opt into the [artifact-owned worker lifecycle](architecture/artifact-lifecycle.md) after draining legacy runs. Confirmed project scope selects an immutable artifact snapshot; workers commit source only and submit bounded structured outcomes. Only a reviewed source merge lets the artifact writer publish canonical completion and dependency progression. `artifact_lifecycle = "legacy"` remains the reversible compatibility gate during migration.

A resumed verification-blocked ticket can close without a new source change. `resume_verification_blocked` records the blocked run as `verification_resumed_run_id`, and the claim keeps that field only for a dispatch from `verification_resumed`. That worker may submit a `completed` outcome with empty `changed_paths`, an unchanged `source_commit`, at least one verification item, and no blocker fields — but only while the earlier run's source merge is recorded. The daemon then skips the source merge and review worker, publishes `done` with a `## Run log` entry naming the earlier run, its summary and its verification, and progresses dependents as for any `done`. Every other run, including a verification-blocked outcome, keeps the non-empty `changed_paths` rule. Codex and Claude workers share this schema and path. Legacy direct-file workers are unchanged: their ticket-file update is always a commit.

Existing direct-file projects move through the [guarded migration, rollback, and reinstall recovery](architecture/artifact-migration.md) workflow. The migration remains local-only without a separately confirmed first normal push, isolates source cleanup in one reviewed commit, and retains every artifact/remote ref during rollback.

Artifact defaults and legacy offers remain behind the [signed installed verification and staged rollout](architecture/artifact-rollout.md) gate. Source suites and the disposable two-device harness cannot substitute for Developer ID signed, mounted, two-device Codex/Claude evidence.

## Troubleshooting

**MCP tools missing.** Confirm the registration:
```bash
codex mcp list | grep relay-orchestrator
```
Re-run if absent: `scripts/relay-orchestrator --install`. For Claude, use `claude mcp list`. Setup repairs a Relay-registered entry that points at an old app path, but it only reports a project `.mcp.json` or `.codex/config.toml` entry that overrides the registration; edit or remove that project entry yourself.

**Tools error with "Orchestrator daemon is not reachable".** The daemon isn't running. Check:
```bash
scripts/relay-orchestrator --status
launchctl print "gui/$(id -u)/com.relay.orchestrator"   # detailed launchd state
tail /tmp/relay_orchestrator.err
```
Restart with `scripts/relay-orchestrator --start`.

**Daemon runtime.** The LaunchAgent runs the Rust daemon the app bundle ships in `Contents/MacOS/relay-orchestrator` (RR-500), for Claude and Codex workers alike; `/tmp/relay_orchestrator.err` logs `daemon runtime: rust` at each launch. A source checkout runs its cargo build (`rust/target/.../relay-orchestrator`). The Python daemon and its `RELAY_ORCHESTRATOR_RUNTIME=python` rollback were removed in RR-487.

**Installed skills still show older foreground-session guidance.** Every Start Session refreshes the installed command and skill files that are still exactly what Relay installed, and keeps files you edited (Relay records each installed file's hash in `~/Library/Application Support/relay-runner/installed-commands.sha256`). To overwrite edited files with the current repo sources:
```bash
scripts/relay-bridge --install-skills
```
`scripts/relay-bridge --refresh-skills` runs the edit-preserving refresh by hand. If you're validating the bundled app instead of the repo checkout, rebuild or reinstall the app first so the bundled scripts match the updated source.

**Voice bridge restarted mid-turn.** The app watchdog checks the voice bridge every 3 s. It reads the pid in `/tmp/voice_bridge.pid` with `kill(pid, 0)` and checks the process's arguments through the kernel, so the check starts no new process. `pgrep` and `ps` run only when that check is inconclusive. A check that cannot run, for example because a process cannot be spawned under heavy memory pressure, counts as unknown, never as dead. The watchdog relaunches the bridge only after two consecutive samples find it dead, or after it has been unreachable for 60 s. A watchdog restart keeps the provider session id. The stopping bridge, the `relay-bridge` launcher and the new bridge therefore keep the provider turn ledger (`/tmp/voice_provider_turns.json`), the claimed command and the command state. If the ledger is missing anyway, the completion hook finds the running turn in the broker database (`/tmp/relay_intent_inbox.sqlite3`). The final reply of the turn that was running still gets spoken. Ending the session or an explicit stop still removes these files. Each restart is recorded as a `bridge_recovery` event in the support diagnostics, and its summary names the probes that failed (`probe=socket_missing`, `pid_signal`, `ps`, `pgrep`, or `none`).

**Worker hangs.** Cancel and inspect:
```
cancel_run --run_id=N --prune_worktree=false
```
Then read `<workspace>/.relay/run.log`. Implementation and review workers have no wall-clock deadline. The daemon performs an advisory health check every 10 minutes by comparing process liveness, worker-log growth, activity, commits, and worktree changes. A live run with no observable progress raises a visible warning but keeps running; only explicit cancellation, process exit/failure, or a separately identified critical condition stops it. Tune the observation interval via `[orchestrator].worker_health_check_seconds` in `config.toml`.

**Daemon uses CPU while idle.** The daemon has no built-in profiler. Sample the running process with macOS's own tools, for example `sample "$(pgrep -f 'MacOS/relay-orchestrator( |$)')" 10` or Instruments' Time Profiler.

**Dispatch fails with "ticket not found".** The orchestrator requires `<repo>/.orchestrator/<ticket_id>.md` to exist before dispatching. Either create the ticket via the board UI (or by hand following [the spec](specs/orchestrator-tickets.md)) and commit it, or fix the `ticket_id` argument if it was a typo.

**Worktree branch already exists.** `cancel_run` with `prune_worktree=true` (the default) deletes the local `relay/<id>` ref after pruning, and `dispatch_ticket` recovers from a stale ref by deleting and recreating off the repo's current default branch. If you hit a leftover ref from before this fix, run `git -C <repo> worktree prune` and `git -C <repo> branch -D relay/<id>` once.

**Old worktrees of failed runs.** Failed, Stalled and Canceled runs keep their worktree and `relay/<id>` branch so their saved work can be inspected or retried. At startup and then hourly the daemon logs a `stale worktrees:` line listing those that ended more than `[orchestrator].stale_worktree_retention_days` (default 7) ago. It only reports them unless `[orchestrator].delete_stale_worktrees = true`, which removes them. It never touches a live run, a run awaiting review or kept for verification or integration, a preserved-run recovery row, a run newer than the retention window, or a run whose workspace a later run of the same ticket now uses.

**Leftover processes.** `GET /v1/maintenance/leftovers` lists processes that finished runs left running, such as a test daemon a worker started, together with the old worktrees above. It stops and removes nothing. Tier 1 entries are verified Relay leftovers: they carry a finished run's `RELAY_RUN_ID` and `RELAY_WORKSPACE`, or they point into its workspace, started during the run and have no terminal. Tier 2 entries only point into a finished workspace, so they may be the user's. The daemon, live runs, live sessions' bridges and the app's processes are never listed. See `docs/specs/orchestrator-http-api.md` § Maintenance.

**Stopping leftovers automatically.** At startup, after the run ledger is reconciled, and then every 15 minutes, the daemon stops the scanner's Tier 1 leftover processes: SIGTERM, a 5-second grace period, then SIGKILL to any still running. Just before each signal it checks the process still has the pid, user and start time the scan saw, so a reused pid is never signalled. Each stop is logged as a `leftover pid …` line and sent as a `run-reconciled` lifecycle trace. Tier 2 matches and old worktrees are never stopped or removed by this step. `[orchestrator].leftover_cleanup` picks the mode: `stop` (the default), `report` (scan and log a `leftover processes (report):` line when the list changes, signal nothing) or `off` (no scan). Any other value is treated as `report`. Start Session also asks for one pass in the background through `POST /v1/maintenance/leftovers/clean`, without waiting for it, and the notch shows a one-line notice such as "Stopped 1 leftover process" only when that pass stopped something. At launch the app removes `/tmp/relay-sessions/<key>` folders that no live session, running bridge or surviving provider owns.

**Workers left running by a previous daemon.** Each run records its provider's pid, process group and start time. When the daemon starts, it stops any worker, spike or reviewer provider that a previous daemon left running, together with its process group and the descendants found under it: SIGTERM first, then SIGKILL after 3 s. The worker's run is marked `Stalled` ("Worker process of the previous daemon was stopped when daemon restarted"), and a reviewer's run goes back to `AwaitingReview`. A process is signalled only while its pid still has the recorded start time, so a pid that macOS has given to another process is never signalled. Runs recorded before this change have no start time, so their processes are never signalled.

## Limits (MVP)

- No cross-machine orchestration.
- No PR opening — worktree is left for human review.
- Concurrency is uncapped by default. Set `[orchestrator].max_concurrent_workers` to make automatic queue drains expose capacity waits and resume when a slot opens.
