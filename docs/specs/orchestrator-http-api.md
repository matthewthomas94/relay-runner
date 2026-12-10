# Orchestrator daemon HTTP API

The contract the orchestrator daemon (`relay-orchestrator`, `rust/relay-orchestrator/`) offers its
clients: the HTTP routes, the files and databases it leaves on disk, the git
commits it writes, and the switches that run it in isolation. The black-box
suite in `tests/contract/` checks this document against a running daemon; the
Rust daemon (RR-448, the default since RR-500) passes it. Behaviour described
here is the Python reference daemon's behaviour as of RR-485, including its
quirks; changing it is a separate, deliberate decision.

## Transport

- HTTP/1.0 over loopback only: the daemon binds `127.0.0.1` on the configured
  `[orchestrator] port` (default `7634`). If that port is taken, or the
  configured port is `0`, it binds an ephemeral port instead.
- Once listening it writes the bound port as decimal text, with no newline, to
  the port file (default `/tmp/relay_orchestrator-<uid>.port`; see
  [Isolation](#isolation)). Clients read the port file and fall back to `7634`.
- Every response is `Content-Type: application/json` with a `Content-Length`.
  Methods other than `GET` and `POST` are answered by the HTTP server library
  itself with `501` and an HTML body.
- `GET` parameters are query-string parameters; a repeated parameter is a list
  where the route says so, otherwise the first value wins. Booleans in queries
  accept `1`, `true` or `yes` (case-insensitive) as true.
- A `POST` body is a JSON object. An empty body, malformed JSON or a JSON value
  that is not an object all read as `{}`, so the route reports its missing
  required field rather than a parse error.
- There is no authentication: the socket is loopback-only. Mutations that need
  a confirmed project carry a `project_scope_token` (below); voice-originated
  mutations carry `relay_command_seq`, `relay_command_id`, `relay_intent_id`
  and `relay_session_key`, which the daemon checks against the voice command
  state file.
- At most 32 requests are served concurrently. The program routes
  (`/v1/program/status`, `/v1/program/dashboard`, `/v1/ready-sweep`,
  `/v1/program/ready-sweep`, `/v1/queue-drain/reconcile`) share 8 of those
  slots; when they are exhausted the route answers `503`
  `{"error": "Program Workspace is busy refreshing; retry shortly.", "retryable": true}`.

### Errors

A failing route answers `{"error": "<message>"}` plus the fields below. The
status comes from the exception the handler raised:

| Status | Raised as | Extra fields |
|---|---|---|
| 400 | `ValueError` (missing or invalid field, unknown id, wrong state) | — |
| 404 | no matching route: `{"error": "no route for <METHOD> <path>"}` | — |
| 404 | `GET /v1/runs/{id}` with an unknown id: `{"run": null}` (no `error`) | — |
| 404 | `POST /v1/messenger/outcomes/{id}/delivered` with an unknown id: `{"outcome": null}` | — |
| 409 | artifact rollout gate refused the write | `error_code`, `recovery` |
| 409 | another writer moved the artifact ref first | `retryable: true` |
| 409 | artifact event collision or identity mismatch | `retryable: false` |
| 409 | the `.orchestrator/` projection could not be materialised | `error_code: "materialization_conflict"`, `retryable: false` |
| 409 | personal storage state refused the operation | `state` |
| 422 | artifact validation (note schema, unknown note, bad request id) | — |
| 500 | `RuntimeError` | — |
| 503 | program refresh unavailable | `retryable: true` |
| 503 | file-system or SQLite I/O failure: `"The local workspace service could not complete I/O; retry shortly."` | `retryable: true` |

A path segment that must be an integer and is not (`/v1/runs/abc`) or an
integer query parameter that is not (`limit=many`) is a `400` whose message is
Python's `invalid literal for int() with base 10: '<value>'`.

**Known defect.** An exception outside this table escapes the handler and the
daemon closes the connection without a response. The reachable case is
`POST /v1/personal-storage/pin` and `/retrieve` without `artifact_id`
(`KeyError`). Clients always send it; a port may answer `400` instead.

### Project scope tokens

Artifact-board routes take `repo_path` and `project_scope_token`. The token is
standard base64 of a compact JSON object (sorted keys) issued by the app from
its project registry (`projects/registry-v2.json`):

```json
{"gitCommonDirectoryFingerprint": "…", "issuedAt": 1786000000.0,
 "projectID": "…", "registrySchemaVersion": 2, "registryRecordUpdatedAt": 1786000000.0,
 "repositoryPath": "/path/to/repo", "version": 1}
```

The daemon accepts it only when the project id, repository path, fingerprint
and `registryRecordUpdatedAt` match the current registry record for
`repo_path`. A project whose board is still tracked files (a *legacy board*)
refuses artifact writes with `400 project is not using the artifact-backed
board writer`.

## Route index

Callers name the non-test code that sends the request: **Board** is
`Sources/relay-runner/Board/OrchestratorClient.swift`, **MCP** is
`Sources/relay-orchestrator-mcp/Tools.swift`, **Bridge** is
`relay-rs bridge` (`rust/relay-rs/src/bridge/`), **Settings** is
`Sources/relay-runner/Settings/PersonalFileStorageSettingsView.swift`,
**Worker prompt** is a URL the daemon writes into a worker's prompt. Routes
marked **none** have no non-test caller today.

| Method | Path | Success | Callers |
|---|---|---|---|
| GET | `/v1/health` | 200 | `scripts/relay-orchestrator`, `VenvInstaller.swift` |
| GET | `/v1/runs` | 200 | MCP, Board, Bridge |
| POST | `/v1/runs` | 202 (200 when already active) | MCP, Board, Bridge |
| GET | `/v1/runs/{run_id}` | 200 (404 unknown) | MCP |
| POST | `/v1/runs/{run_id}/cancel` | 200 | MCP |
| GET | `/v1/runs/{run_id}/review` | 200 | MCP |
| POST | `/v1/runs/{run_id}/review` | 202 | MCP |
| POST | `/v1/runs/{run_id}/review/decision` | 200 accept, 202 retry | Worker prompt (review) |
| GET | `/v1/runs/{run_id}/outcome` | 200 | Worker prompt (artifact implementation) |
| POST | `/v1/runs/{run_id}/outcome` | 202 | Worker prompt (artifact implementation) |
| POST | `/v1/runs/{run_id}/resume-verification` | 200 (202 when redispatched) | MCP |
| POST | `/v1/runs/reconcile-preserved` | 200 | MCP |
| POST | `/v1/runs/recover-preserved-collision` | 200 | MCP |
| POST | `/v1/ready-sweep` | 200 | Board |
| POST | `/v1/program/ready-sweep` | 200 | Board |
| GET | `/v1/queue-drains` | 200 | MCP |
| GET | `/v1/maintenance/leftovers` | 200 | none |
| POST | `/v1/maintenance/leftovers/clean` | 200 | App (Start Session) |
| POST | `/v1/queue-drains/{drain_id}/cancel` | 200 | none |
| POST | `/v1/queue-drain/reconcile` | 200 | MCP |
| GET | `/v1/program/status` | 200 | MCP, Board, Bridge |
| GET | `/v1/program/dashboard` | 200 | Board |
| POST | `/v1/program/capture` | 201 | MCP |
| POST | `/v1/orchestrator-actions` | 202 | none |
| GET | `/v1/agent-presence` | 200 | App (Start Session) |
| POST | `/v1/agent-presence` | 200 | MCP |
| POST | `/v1/agent-presence/declare` | 200 | MCP |
| POST | `/v1/agent-notices/claim` | 200 | Bridge, hook |
| GET | `/v1/checkout-claims` | 200 | MCP |
| POST | `/v1/checkout-claims/write` | 200 | Hook |
| POST | `/v1/checkout-claims/claim` | 200 (409 held by another agent) | MCP |
| POST | `/v1/checkout-claims/release` | 200 (409 held by another agent) | MCP |
| GET | `/v1/orchestrator-sessions` | 200 | Bridge |
| POST | `/v1/orchestrator-session/ensure` | 201 created, 200 existing | Bridge |
| POST | `/v1/orchestrator-session/heartbeat` | 200 | Bridge |
| POST | `/v1/orchestrator-session/stop` | 200 | Bridge |
| POST | `/v1/orchestrator-session/command` | 202 | Bridge |
| GET | `/v1/messenger/outcomes` | 200 | Bridge |
| POST | `/v1/messenger/outcomes/{outcome_id}/delivered` | 200 (404 unknown) | Bridge |
| POST | `/v1/messenger/outcomes/{outcome_id}/attempt` | 202 | Bridge |
| POST | `/v1/continuity/observation` | 202 | Bridge |
| GET | `/v1/continuity-reports/{report_id}` | 200 | MCP |
| POST | `/v1/continuity-reports/{report_id}/proposals/{proposal_id}/review` | 200 | MCP |
| POST | `/v1/spikes/follow-ups/propose` | 201 created, 200 existing | MCP, Board |
| POST | `/v1/spikes/follow-ups/{batch_id}/proposals/{proposal_id}/review` | 200 | MCP, Board |
| POST | `/v1/artifacts/tickets/claim-next-id` | 201 | Board |
| POST | `/v1/artifacts/tickets/write` | 200 | Board |
| POST | `/v1/artifacts/tickets/delete` | 200 | Board |
| POST | `/v1/artifacts/attachments/write` | 200 | Board |
| GET | `/v1/artifacts/dependencies/{ticket_id}` | 200 | Board |
| GET | `/v1/artifacts/rollout` | 200 | none |
| GET | `/v1/artifacts/retention/preview` | 200 | none |
| GET | `/v1/artifacts/retention/status` | 200 | none |
| POST | `/v1/artifacts/retention/apply` | 200 | none |
| POST | `/v1/artifacts/retention/retry` | 200 | none |
| GET | `/v1/artifacts/storage` | 200 | none |
| GET | `/v1/artifacts/history/search` | 200 | Board |
| POST | `/v1/artifacts/history/chat` | 200 | Board |
| GET | `/v1/artifacts/history/{artifact_id}` | 200 | Board |
| GET | `/v1/artifacts/history/{artifact_id}/attachments/{filename}` | 200 | none |
| POST | `/v1/artifacts/history/{artifact_id}/restore` | 200 | Board |
| POST | `/v1/artifacts/history/{artifact_id}/reopen` | 200 | Board |
| GET | `/v1/artifacts/notes` | 200 | MCP, Board |
| GET | `/v1/artifacts/notes/{identity}` | 200 | MCP, Board |
| POST | `/v1/artifacts/notes/create` | 201 | Board |
| POST | `/v1/artifacts/notes/chat` | 200 | Board |
| POST | `/v1/artifacts/notes/{note_id}/update` | 200 | Board |
| POST | `/v1/artifacts/notes/{note_id}/retry-metadata` | 200 | Board |
| POST | `/v1/artifacts/notes/{note_id}/archive` | 200 | none |
| POST | `/v1/artifacts/notes/{note_id}/delete` | 200 | Board |
| POST | `/v1/artifacts/notes/{note_id}/cancel` | 200 | Board |
| GET | `/v1/artifacts/digests` | 200 | Board |
| GET | `/v1/artifacts/digests/{digest_id}` | 200 | Board |
| POST | `/v1/artifacts/digests/create` | 201 | Board |
| POST | `/v1/artifacts/digests/chat` | 200 | Board |
| POST | `/v1/artifacts/digests/{digest_id}/delete` | 200 | Board |
| POST | `/v1/artifacts/digests/{digest_id}/retry` | 200 | Board |
| GET | `/v1/general/tasks` | 200 | none |
| POST | `/v1/general/tasks` | 201 | none |
| GET | `/v1/general/tasks/{task_id}` | 200 | none |
| POST | `/v1/general/tasks/{task_id}/dispatch` | 202 | none |
| POST | `/v1/general/tasks/{task_id}/review` | 200 | none |
| POST | `/v1/general/tasks/{task_id}/cancel` | 200 | none |
| POST | `/v1/general/tasks/{task_id}/artifact` | 200 | none |
| GET | `/v1/personal-storage/status` | 200 | Settings |
| GET | `/v1/personal-storage/account` | 200 | Settings |
| GET | `/v1/personal-storage/files` | 200 | none |
| POST | `/v1/personal-storage/sign-in` | 200 | Settings |
| POST | `/v1/personal-storage/configure` | 200 | Settings |
| POST | `/v1/personal-storage/disconnect` | 200 | Settings |
| POST | `/v1/personal-storage/sync` | 200 | Settings |
| POST | `/v1/personal-storage/policy` | 200 | Settings |
| POST | `/v1/personal-storage/pin` | 200 | none |
| POST | `/v1/personal-storage/retrieve` | 200 | none |

`tests/contract/orchestrator_route_inventory.py` reads this table and the
suite fails when a route is listed twice or a path parameter is not in the
`<name>` form. (Until RR-487 it also compared the table with the Python
daemon's handlers.) The suite also
sends every row to the running daemon with empty input and compares the
status and error with `golden/orchestrator/routes/empty-input.json`.

## Runs

A run is one worker attempt at one ticket. `id` is the SQLite row id in
`runs.db`. The run object every route returns:

| Field | Meaning |
|---|---|
| `id`, `ticket_id`, `repo_path`, `attempt` | identity; `attempt` counts runs of the ticket |
| `state` | see below |
| `workspace_path`, `branch` | the worktree under `workspace_root` named `<repo>-<8 hex>-<ticket id lowercased>` and its `relay/<ticket id lowercased>` branch |
| `execution_mode` | `implementation` or `spike` |
| `started_at`, `ended_at` | Unix seconds (float); `ended_at` is `null` while active |
| `exit_code`, `last_error`, `pid` | worker result; `-1` for a refused dispatch, `-15` for a cancel |
| `activity`, `activity_at` | last progress line the worker emitted |
| `provider_key`, `model_alias`, `worker_model`, `worker_effort`, `worker_sizing_rationale`, `worker_provider_notes` | the resolved worker sizing |
| further fields | review, verification and queue bookkeeping; the golden files in `golden/orchestrator/runs/` hold the full shape |

States: `Claimed`, `Running`, `Reviewing`, `AwaitingReview`, `Merged`,
`Failed`, `Canceled`, `VerificationBlocked`, `IntegrationBlocked`,
`MergeConflict`, `Stalled`; spikes add `SpikeResultReady` and
`SpikeCompleted`. `Claimed`, `Running` and `SpikeResultReady` are active.

- `GET /v1/runs?state=&limit=100` → `{"runs": [run, …]}`, newest first.
- `POST /v1/runs` dispatches a ticket. Body: `ticket_id`, `repo_path`
  (required); `context` (text appended to the worker prompt), `source`
  (default `direct`), `project_scope_token` (required for an artifact board),
  `dispatcher_session_key`, voice fields. → `202 {"already_active": false, "run": run}`
  or `200 {"already_active": true, "run": run}` for the live run. Errors (400):
  `ticket_id is required`, `repo_path is required`, `<path> is not a git
  repository`, `ticket <id> not found`, `missing worker sizing metadata: …`
  (also recorded as a `Failed` run with `exit_code -1`), `… is verification
  blocked`, and dependency/queue refusals. A ticket whose dependencies are not
  `done` is queued instead: `202 {"queued": true, "already_active": false,
  "run": null, "waiting_on": [ticket ids]}` (see
  [Queue drains](#queue-drains-and-the-ready-sweep)). On an artifact board a
  dispatch without a valid scope token is `422 artifact lifecycle dispatch
  requires a confirmed project scope token`.
- `GET /v1/runs/{id}` → `{"run": run}`; unknown → `404 {"run": null}`.
- `POST /v1/runs/{id}/cancel` body `prune_worktree` (default true) →
  `{"canceled": true, "run": run, "worktree_removed": bool}`; `worktree_removed`
  and `worktree_error` are present only when pruning. A terminal run →
  `{"canceled": false, "reason": "run is in terminal state <state>", …}`.
  Unknown → 400 `unknown run_id <id>`.
- `GET /v1/runs/{id}/review` → `run`, `review_needed`, `ticket_status`,
  `ticket_run_log`, `branch_commits`, `branch_diff_stat`,
  `branch_diff_name_status`, `log_tail`, `verification_evidence`.
- `POST /v1/runs/{id}/review` body `context` → `202 {"review_dispatched": bool, …}`;
  400 `… is not awaiting review`.
- `POST /v1/runs/{id}/review/decision` body `decision` (`accept` | `retry`),
  `reason`, `redispatch` (default true). Accept → `200 {"accepted": true,
  "run": run, "worktree_removed": bool, "promoted": [ticket ids], …}`; retry →
  `202`. 400 `decision must be 'accept' or 'retry'`, `… is not awaiting review`.
- `GET|POST /v1/runs/{id}/outcome` exist only for artifact-board runs. POST
  body: `status` (`completed` | `verification_blocked`), `summary`,
  `changed_paths`, `verification`, `source_commit`, and for a blocked run
  `verification_blocker`, `verification_resume` → `202 {"accepted": true,
  "outcome": {…}}`. 400 for a legacy run (`uses the legacy ticket lifecycle`,
  `is not accepting a worker outcome`). The outcome is checked against the
  worker branch when the worker exits: a `source_commit` that is not the
  worker's HEAD fails the run (`exit=0 but ticket incomplete: structured
  outcome source_commit does not match worker HEAD`) and publishes
  `Record failed for <TICKET> run <id>`, returning the ticket to `backlog`.
- `POST /v1/runs/{id}/resume-verification` body `reason` (required),
  `redispatch` (default true) → `{"resumed": true, "reason", "resume_commit",
  "previous_run", "redispatched": run | null}`; `202` when redispatched.
  400 `reason is required`, `… is not verification blocked`.
- `POST /v1/runs/reconcile-preserved` and `/recover-preserved-collision`
  body `repo_path`, `ticket_id` → `{"reconciled": bool, "source":
  "canonical-ticket" | "existing-ledger", "run": run}`.

### Legacy and artifact lifecycles

On a **legacy board** the worker commits its source change and the ticket
update on `relay/<id>`; the daemon checks the ticket says `done` (or
`verification_blocked`) with the run id and a run-log entry, then a review
worker posts its decision and the daemon merges into the checked-out branch
with the message `merge <TICKET> worker run <id>`. On an **artifact board** the
worker commits source only and posts an outcome; the daemon publishes the
claim (`Claim <TICKET> for run <id>`) and the reviewed outcome (`Publish
reviewed outcome for <TICKET> run <id>`) as commits on
`refs/heads/relay/artifacts`. Accepting a run moves dependents whose
dependencies are all done from `backlog` to `ready` and dispatches them
(`source: dependency-progression`). A spike's worker returns a structured
result; the daemon writes the report into the ticket and never merges.

## Queue drains and the ready sweep

- `POST /v1/ready-sweep` body `repo_path` (required), `trigger`,
  `project_scope_token` → `{"repo_path", "trigger", "promoted", "dispatched":
  [{"ticket_id", "run_id"}], "skipped": [{"ticket_id", "reason"}], "drain"}`:
  dispatches every `ready` ticket whose dependencies are done and records the
  rest with a reason (`dependencies_not_done`, `status:<status>`). The sweep
  opens or updates the project's queue drain, returned as `drain`.
- `POST /v1/program/ready-sweep` body `trigger` → the same for every
  registered project: `{"trigger", "projects", "dispatched", "skipped"}`.
- `GET /v1/queue-drains?repo_path=&include_terminal=false&limit=20` →
  `{"queue_drains": [drain, …]}`. A drain id is
  `drain-<12 hex of repo, branch and provider>-<sequence>`.
- `POST /v1/queue-drain/reconcile` body `repo_path` or `repo_paths`, `trigger`
  → `{"trigger", "projects": […]}`.
- `POST /v1/queue-drains/{drain_id}/cancel` body `reason` → `{"queue_drain":
  drain}` with `state: canceled`; 400 `unknown queue drain <id>`. A drain
  completes (`state: completed`) once every observed ticket is done.

## Maintenance

- `GET /v1/maintenance/leftovers` → `{"mode": "report", "leftovers": […],
  "processes_scanned", "unreadable_processes", "grace_seconds"}` (RR-506).
  Report-only: it signals no process and removes nothing. Each leftover has
  `kind` (`process` or `worktree`), `tier` and `reason`, sorted by tier and
  pid. A process entry adds `pid`, `ppid`, `pgid`, `started_at`, `tty`,
  `command` (the executable's name only), `evidence` (`environment` or
  `path`), and the owning run's `run_id`, `ticket_id`, `run_state`,
  `repo_path`, `workspace_path` and `run_ended_at`. A worktree entry is a row
  of the stale-worktree sweep in report mode.
  - **Tier 1**, a verified Relay leftover: a process with no controlling
    terminal that carries the `RELAY_RUN_ID` and `RELAY_WORKSPACE` of a
    finished run (`Merged`, `Failed`, `Stalled`, `Canceled`,
    `SpikeCompleted`), or whose executable or command line points into a
    finished run's workspace and that started while that run was running;
    and the worktree of an old failed run.
  - **Tier 2**, a path-only match: it points into a finished run's workspace
    but started outside every run of it, or it has a controlling terminal.
  - Never listed: another user's process, the daemon with its ancestors and
    descendants, a live run's provider with its group and descendants, the
    bridge of each orchestrator session that is not stopped and of each
    `voice_bridge.pid`, the processes of the app bundle the daemon runs
    from with their descendants, anything pointing into a workspace or
    ticket with an open run, a run that ended less than `grace_seconds`
    (120) ago, and a process whose command line cannot be read (counted in
    `unreadable_processes`). Workspace paths match on a path boundary only,
    so `…-rr-48` never claims `…-rr-485/…`. macOS hides the environment of
    Apple platform binaries such as `/bin/sh`, so their tags cannot be read
    and only a path can attribute them.
  - This route always reports. The daemon's own background cleanup (RR-507)
    stops Tier 1 process leftovers at startup and every 15 minutes unless
    `[orchestrator] leftover_cleanup` is `report` or `off`; see
    `docs/orchestrator.md`.
- `POST /v1/maintenance/leftovers/clean` → `{"mode", "leftovers", "stopped":
  [{"pid", "command", "run_id", "ticket_id", "evidence", "outcome"}, …]}`
  (RR-508). Runs one pass of that background cleanup now, in the configured
  mode: Tier 1 process leftovers get SIGTERM, a 5-second grace period, then
  SIGKILL. `outcome` is `terminated`, `killed`, `survived` or `gone` (it had
  exited or its pid was reused, so nothing was sent). `stopped` is empty in
  `report` mode or when nothing qualified; in `off` mode only `mode` is
  returned. A failed scan is a 500 with `error`. The app calls it in the
  background at Start Session and shows a one-line notice only when a
  process was terminated or killed.

## Program, sessions, messenger and continuity

- `GET /v1/program/status?query=summary&provider=&limit=8` → `{"query",
  "provider", "message", "items", "counts", …}`.
- `GET /v1/program/dashboard?provider=&limit=0&trigger=program-board-refresh&repo_path=…&sweep=1`
  → one status object per lane (`summary`, `backlog`, …); `sweep=0` skips the
  ready sweep it otherwise runs first.
- `POST /v1/program/capture` body `repo_path`, `entries` (required),
  `ticket_id`, `run_id`, `provider`, `context`, `capture_id`, `source`,
  `project_scope_token`, `relay_session_key` (presence only) → `201`.
- `POST /v1/orchestrator-actions` body `repo_path` (required), `actions`,
  `request_id`, voice fields → `202`. Its `relay_session_key` also records
  presence.
- `GET /v1/orchestrator-sessions?repo_path=&limit=100` → `{"orchestrator_sessions": […]}`.
- `POST /v1/orchestrator-session/ensure` body `repo_path` (required),
  `provider`, `model`, `effort`, `source`, `pid`, `state` (default `idle`),
  `command_action_states` → `{"orchestrator_session": {…, "created": bool}}`,
  `201` when created.
- `POST /v1/orchestrator-session/heartbeat` body `session_id` or `repo_path`,
  `provider`, `state`; `/stop` body `session_id` or `repo_path`, `reason`.
  400 `orchestrator session not found`.
- `POST /v1/orchestrator-session/command` body `repo_path`, `source_text`,
  `relay_command_seq`, `relay_command_id`, `intent_id`, `within_turn_order`,
  `session_id`, `provider`, `recovery_generation`, `context`, `action`,
  `outcome`, `target`, `disposition`, `cancellation_scope`, `lifecycle_state`,
  `received_at`, `status` (default `received`), `defer_processing` → `202`.
- `GET /v1/messenger/outcomes?repo_path=&provider=&limit=20&session_key=&live_session_keys=a,b`
  → `{"outcomes": […]}`; `POST …/{id}/delivered` → `{"outcome": …}` (404
  `{"outcome": null}` when unknown); `POST …/{id}/attempt` → `202 {"ok": true}`
  for any id.
- `POST /v1/continuity/observation` → `202`; 400 `continuity event requires session_id`.
- `GET /v1/continuity-reports/{id}`; `POST …/proposals/{pid}/review` body
  `decision` (`edit` | `accept` | `reject`), `updates`, `target_repo_path`,
  voice fields.
- `POST /v1/spikes/follow-ups/propose` body `origin_repo_path`,
  `origin_ticket_id`, `origin_run_id`, `proposals` (list), `provider` → `201`
  when a batch is created; `POST …/{batch}/proposals/{pid}/review` body
  `decision`, `updates`, voice fields.

## Agent presence

Which repositories each running agent works in, and the one-way notices the
other agents receive (RR-525; [Agent presence](../agent-presence.md)). A
session runs while `<runtime>/relay-sessions/<key>/` exists, is this user's
directory and holds a `session_agent` file naming one of the four agents.

- `GET /v1/agent-presence?exclude_agent=` → `{"agents": […], "startup_text"}`.
  Read only. `agents` has one object per agent (`agent`, `name`, `running`,
  `session_key`, `last_activity`, `repositories`, each repository with the
  `tickets` the agent wrote or dispatched there), in the order Puck,
  Isabella, George, Sky, without `exclude_agent`; `startup_text` describes the
  other running agents for a starting session's instructions.
- `POST /v1/agent-presence` body `relay_session_key` → `agents` plus the
  caller's undelivered notices, which this delivers: `notices` (each
  `{"text"}`), `omitted_notices`, `notice_block`. Without a key, no notices.
  400 `invalid relay_session_key`.
- `POST /v1/agent-presence/declare` body `relay_session_key` (required),
  `repo_path` (required, a directory), `note` (first line kept, 200
  characters), optional `paths` (strings, the first 20 kept, RR-526) →
  `declared` (`entered`, `refreshed`, `ignored`), `agents` and the caller's
  notices. The agents sharing the repository get the declaration as a notice.
  400 `relay_session_key is required`, `repo_path is required`,
  `relay_session_key names no running Relay agent session`, `paths must be a
  list of strings`.
- `POST /v1/agent-notices/claim` body `relay_session_key` → `notices`,
  `omitted_notices`, `notice_block`; each notice is delivered once, the
  newest ten when more are pending.

Presence is also recorded by `POST /v1/runs` (`dispatcher_session_key`, else
`relay_session_key`), `POST /v1/artifacts/tickets/claim-next-id` and
`/tickets/write` (optional `relay_session_key`), `POST
/v1/orchestrator-actions` and `POST /v1/program/capture`
(`relay_session_key`). Without a key they record nothing. The general-tasks
folder is never recorded.

RR-526: while two running agents share a repository, a ticket created or
edited through `/tickets/write` or `POST /v1/orchestrator-actions`, a new or
queued dispatch through `POST /v1/runs` or a batch's `request_worker`, and the
merge or failure of a run whose dispatcher was bound
(`dispatcher_session_key`) each queue an action notice for the other agents
sharing it. Replayed writes and already-active dispatches send none. These
change no response shape.

`GET /v1/agent-presence` and `POST /v1/agent-presence` also return
`checkout_claims`, the current [checkout claims](#checkout-claims).

## Checkout claims

At most one agent holds the claim on a registered project's checkout (RR-527;
[Checkout claims](../agent-presence.md#checkout-claims)). A path is in a
claimable checkout when the longest registered repository containing it is
not general-tasks, the path is not under the daemon's workspaces or data root,
and it is not under a `.claude/worktrees` directory. A claim is released by
its holder, when its session's spool goes and 30 minutes after its last
write. Each claim is `agent`, `name`, `session_key`, `repo_path`,
`repository`, `purpose`, `claimed_at`, `last_write`, `expires_at` and
`last_write_ago`.

- `GET /v1/checkout-claims` → `{"checkout_claims": […]}`. Read only.
- `POST /v1/checkout-claims/write` body `relay_session_key`, `paths` (the
  files or directories a tool call changes), `action` (one line; the purpose
  when this write takes the claim) → always 200 with `checkouts` (the
  claimable checkouts the paths are in) and `decision`: `allow` with
  `claimed` (`taken`, `refreshed`, or null when nothing is enforced: no
  claimable checkout, or no running agent has the key), or `refuse` with
  `message` (the holder's name, purpose and last write, and the rule to stop
  and ask the user) and the holder's `claim`. 400 `invalid
  relay_session_key`.
- `POST /v1/checkout-claims/claim` body `relay_session_key`, `repo_path`,
  `purpose` (all required) → `claimed` (`taken` or `refreshed`, which also
  replaces the purpose), `claim`, `checkout_claims`. 409 with the refusal in
  `error` and the holder's `claim` when another agent holds it. 400
  `relay_session_key is required`, `repo_path is required`, `purpose is
  required`, `repo_path … is not a registered project's checkout`,
  `relay_session_key names no running Relay agent session`.
- `POST /v1/checkout-claims/release` body `relay_session_key` (required),
  `repo_path` (optional; every claim the caller holds when empty) →
  `released` (the claims released, possibly none), `checkout_claims`. 409
  when another agent holds it.

Taking and releasing a claim queues one agent notice for every other running
agent.

## Artifact board, history and retention

All take `repo_path` and `project_scope_token` (query for `GET`, body for
`POST`). Writes are one commit each on `refs/heads/relay/artifacts`, followed
by re-materialising the untracked `.orchestrator/` projection in the working
tree; `golden/orchestrator/board/` holds every commit byte for byte.

- `POST /v1/artifacts/tickets/claim-next-id` body `request_id` → `201
  {"ticket_id", "id", "prefix", "idempotent", "artifact_commit"}`; reusing a
  `request_id` for a different claim is refused.
- `POST /v1/artifacts/tickets/write` body `ticket_id`, `markdown_base64`,
  `request_id`; the daemon adds `artifact_id` and `user_edited_at` to the
  frontmatter.
- Both take an optional `relay_session_key`, which records the caller's
  [presence](#agent-presence) in the repository.
- `POST /v1/artifacts/tickets/delete` body `ticket_id`, `request_id`;
  deleting a missing ticket succeeds and writes nothing.
- `POST /v1/artifacts/attachments/write` body `ticket_id`, `filename` (no
  path), `mime_type`, `content_base64`, `request_id`; stored at
  `.orchestrator/attachments/<ticket>/<filename>`.
- `GET /v1/artifacts/dependencies/{ticket_id}` → the ticket's dependency and
  dependent summary.
- `GET /v1/artifacts/rollout` → `{"status", "rollout": {…}}`, no project.
- `GET /v1/artifacts/retention/preview`, `/retention/status`, `/storage`;
  `POST /retention/apply` body `request_id` (required), `provider`,
  `confirm_github_exposure`; `POST /retention/retry` body
  `confirm_github_exposure`. The policy (`terminal-count-v1`) keeps the newest
  25 done or canceled tickets; the preview names the rest in
  `eviction_candidate_ids`. Archival needs a GitHub remote: on a local-only
  project `status` reports `state: blocked` and `apply` is `422 terminal
  cleanup remains preview-only until a GitHub remote is selected and
  confirmed`, writing nothing.
- `GET /v1/artifacts/history/search?query=` → `{"history": […], "recovery"}`;
  `GET /history/{artifact_id}?online=&confirm_github_exposure=`;
  `GET /history/{artifact_id}/attachments/{filename}`; `POST
  /history/{artifact_id}/restore|reopen` body `request_id` (required),
  `provider`, `online`, `confirm_github_exposure`.
- `POST /v1/artifacts/history/chat` body `repo_path`, `project_scope_token`,
  `request_id` (non-empty string), optional `artifact_id` (absent or `null`
  means the repository's whole history) and `messages` (as the notes chat) →
  `{"reply", "artifact_ids"}`. Each question is the notes chat's one
  tool-free, subscription-only provider call, with a ticket-history system
  prompt; nothing is saved. Ticket text is only what `GET
  /history/{artifact_id}` returns without `online`: the chat never deepens the
  artifact ref or confirms GitHub exposure, and ignores `online` and
  `confirm_github_exposure` in its body. A ticket whose text needs the network
  (or failed verification) is listed by id, title, status and date with
  `markdown_available: false` and its `availability`, and the answer says its
  text is not available here. With `artifact_id`, the prompt holds that
  ticket's Markdown (past 100,000 characters the start and end are kept with
  the middle-cut marker) and `artifact_ids` is that ticket when its text was
  included. Without it, the prompt holds every archived ticket's id, title,
  status and date, newest first (within 40,000 characters), plus the Markdown
  of the offline tickets that best match the user's turns (a turn naming a
  ticket id first, then shared words), added within 60,000 characters;
  `artifact_ids` names them, newest first. A repository without an artifact
  archive chats over an empty history. Errors: 400 for a missing
  `request_id`, a malformed `artifact_id` or `messages`; 422 for an unknown
  ticket; provider failures answer the notes chat's 504, 503 and 502 bodies.

## Notes

The global notes library lives under the state root (`notes/`, `files/`) and
is independent of `repo_path`.

- `GET /v1/artifacts/notes?limit=50&after=` → `{"notes", "artifact_commit",
  "limit", "has_more", "total_count", "next_cursor", "sync"}`.
- `GET /v1/artifacts/notes/{identity}` (note id or artifact id) → one note;
  422 `no unique project note matches '<identity>'`.
- `POST /v1/artifacts/notes/create` body `request_id`, `created_at`,
  `capture_started_at`, `captured_at`, `recording_state`,
  `checkpoint_reason`, `segments`, `capture_ended_at`, `provider` → `201`.
  A repeated `request_id` answers the first result with `idempotent: true`
  and writes nothing. Each change schedules a metadata worker (the
  `[general]` provider CLI with a JSON schema, after a 2-second debounce) that
  fills `title` and `summary` and commits `Update metadata for Relay project
  note <id>`. A Claude reply must be `{"type": "result", "subtype": "success",
  "is_error": false, "structured_output": {"title", "summary"}}`; any other
  reply leaves `metadata.state: failed` with an `error_code`. Notes are stored
  in a git repository at `<state root>/notes`, one commit per change on
  `refs/heads/relay/artifacts`; `golden/orchestrator/notes/` holds them.
- `POST …/{note_id}/update` body `request_id`, `update` (object), `provider`;
  `…/retry-metadata`; `…/archive` body `artifact_id`, `archived_at`,
  `request_id`, `provider`; `…/delete` and `…/cancel` (cancel also stops a
  recording) body `artifact_id`, `request_id`. A malformed note id is 400
  `invalid unpadded note ID: '<id>'`; schema errors are 422.
- `POST /v1/artifacts/notes/chat` body `request_id` (non-empty string),
  optional `note` (note id or artifact id; absent or `null` means the whole
  library), `messages` (ordered `{"role": "user"|"assistant", "text"}`, the
  last one the user's new question, at most 8,000 characters) → `{"reply",
  "note_ids"}`. Each question is one tool-free, subscription-only provider
  call with the metadata worker's launch line, isolated environment and
  `[general]` provider and model, a chat system prompt and a plain-text
  answer (Claude's `result` in its JSON envelope, Codex's last message).
  Nothing is saved and no provider session persists. The prompt carries the
  notes as quoted JSON material and the 10 latest earlier turns (oldest
  dropped first, each kept to 4,000 characters). With `note`, it holds that
  note's title, capture date, summary and transcript (past 100,000 characters
  the start and end are kept with a `[… middle cut: N characters omitted …]`
  marker) and `note_ids` is that note. Without it, it holds every note's
  title, date and summary, newest first (within 40,000 characters), plus the
  transcripts of the notes sharing the most words with the user's turns,
  added within 60,000 characters; `note_ids` names the notes whose
  transcripts were included, newest first. Errors: 400 for a missing
  `request_id`, a malformed `note` or `messages`, or a last message that is
  not the user's; 422 for an unknown note, as `GET …/{identity}` answers;
  `{"error", "error_code", "retryable"}` with 504 `timeout` when the provider
  has not answered within 120 seconds (its process group is killed), 503
  `cli_unavailable`, `provider_unavailable`, `model_unavailable` or
  `subscription_unverified` (the error sends the user to subscription
  sign-in, never an API key), and 502 for any other provider failure.

## Digests

The personal digest library (RR-625) lives under the state root in
`digests/`, beside the notes library, one folder per digest: `digest.md`
(front matter of `key: <JSON value>` lines — `id`, `title`, `source_kind`,
`source_url`, `file_name`, `created_at`, `updated_at`, `status`, `progress`,
`error_code`, `error_message`, `duration`, `source_truncated` — and the
summary as its body), `source.txt`, `script.json`, `audio.m4a` and
`timings.json`. Only the daemon reads and writes them.

- `POST /v1/artifacts/digests/create` body `title` (a hint), `source_kind`
  (`url`, `text` or `file`), `source_url` (http or https, for `url`),
  `file_name` (for `file`) and `text` (the extracted text) → `201
  {"digest"}`. Text past 100,000 characters is cut, `source_truncated` is
  true and `digest.md` says so. 400 for another kind, a missing URL or file
  name, or empty text.
- `GET /v1/artifacts/digests` → `{"digests", "total_count"}`, newest first;
  `GET …/{digest_id}` → `{"digest"}` with `folder`, `audio_path` (once
  ready), `script` and `timings`. A malformed id is 400, an unknown one 422.
- `POST …/{digest_id}/delete` → `{"id", "deleted": true}`, stopping its job;
  `POST …/{digest_id}/retry` puts a `failed` digest back in the queue → `{"digest"}`
  (400 for a ready one).
- `POST /v1/artifacts/digests/chat` body `request_id` (non-empty string),
  optional `digest` (a digest id; absent or `null` means the whole library)
  and `messages` (as the notes chat) → `{"reply", "digest_ids"}`. Each
  question is the notes chat's one tool-free, subscription-only provider call
  with the same `[general]` provider and model, a digest system prompt and
  the same caps on earlier turns and the question; nothing is saved. Digests
  travel as quoted, untrusted JSON material. With `digest`, the prompt holds
  its title, date, status, summary, `source` (`source.txt`) and `script` (the
  dialogue as `Speaker: text` paragraphs) within 100,000 characters together
  (the script keeps at least half when both do not fit; each part past its
  share keeps its start and end with the middle-cut marker and
  `source_cut`/`script_cut`), and `digest_ids` is that digest. Without it,
  the prompt holds every digest's title, date, status and summary, newest
  first (within 40,000 characters), plus the source and script of the
  digests sharing the most words with the user's turns, added within 60,000
  characters; `digest_ids` names them, newest first. Errors: 400 for a
  missing `request_id`, a malformed `digest` id or `messages`; 422 for an
  unknown digest; provider failures answer the notes chat's 504, 503 and 502
  bodies.
- The job runs `extracted → writing_script → recording → ready`, or `failed`
  with an `error_code` and a short `error_message`. Each step skips itself
  when its output exists, so a retry resumes at the failed step, and the
  daemon queues every unfinished digest again when it starts. The script is
  one tool-free, subscription-only `claude` call (the notes' launch line with
  `--json-schema`) pinned to `claude-opus-5-5` at `--effort medium`, whatever
  provider Settings names; the source travels on stdin as quoted JSON
  material. It is checked for its word target (Kokoro's measured 185 words a
  minute: about 3 minutes, plus a minute per 1,500 source words beyond the
  first 1,500, at most 12; within 25%), the `isabella` and `puck` speakers
  and no web addresses, code or markdown, and asked for again at most twice
  with stricter instructions before it fails as `script_invalid`. Recording
  runs `relay-speech render` (`RELAY_SPEECH_BINARY`, else beside the daemon)
  as a child process, one at a time, and its per-turn lines become
  `progress` ("Recording 7 of 18"). Codex is not used for scripts.

## General tasks and personal storage

- `GET /v1/general/tasks?limit=100` → `{"tasks", "total_count", "scope": "general"}`;
  `GET /v1/general/tasks/{id}`; `POST /v1/general/tasks` body `title`,
  `description`, `acceptance_criteria`, `request_id` (title, description and
  request id required) → `201`; `POST …/{id}/dispatch` body `provider` → `202`;
  `…/review` body `run_id`, `approve` (bool), `summary`; `…/cancel` and
  `…/artifact` body `run_id` (and `artifact_id`). Unknown → 400 `General task not found`.
- `/v1/personal-storage/*` routes return the storage status object (`state`,
  `message`, `connected`, `destination`, `files_root`, `budget_bytes`,
  `retention_days`, `usage`, …) except `account`, `files` (`{"files": […]}`,
  `query` parameter), `sign-in` (`{"state", "device_code", "url"}`) and
  `retrieve` (`{"reference", "content_base64"}`). State refusals are 409 with
  `state`.

## Files and databases

Under the data root (default `~/Library/Application Support/relay-runner/orchestrator/`):

| File | Contents |
|---|---|
| `runs.db` | `runs` table: one row per run |
| `runs.json` | board live-state index, below |
| `queue_drains.db` | queue drains and their items |
| `orchestrator_sessions.db` | foreground PM sessions |
| `orchestrator_commands.db` | voice command ledger |
| `messenger_outcomes.db` | worker lifecycle outcomes awaiting speech |
| `followup_proposals.db` | spike follow-up batches and proposals |
| `continuity_reports.db` | continuity reports and permanent-fix drafts |
| `graphify.db` | program index |
| `agent_presence.json` | agent presence and undelivered agent notices (RR-525) |
| `continuity_incidents.jsonl`, `continuity_agent_events.jsonl` | continuity audit logs |
| `workspaces/` | default `workspace_root` for worktrees |

The parent directory (the state root) holds `projects/registry-v2.json` (owned
by the app), `program/projects.json`, the artifact rollout state and
per-project artifact state (`artifacts/`, `locks/`), the notes library
(`notes/`, a git repository), the digest library (`digests/`), personal storage (`files/`,
`personal-storage/catalog.sqlite3`) and the General task ledger
(`general/work.db`).

`runs.json` is rewritten atomically (temp file and rename) on every run
transition and periodically. `Sources/relay-runner/Board/RunStateStore.swift`
decodes it:

```json
{"runs": [{"ticket_id": "CT-1", "repo_path": "/repo", "run_id": 1, "state": "Merged",
           "attempt": 1, "started_at": 0.0, "ended_at": 0.0, "last_error": null,
           "workspace_path": "/ws/repo-0a1b2c3d-ct-1", "branch": "relay/ct-1",
           "execution_mode": "implementation", "activity": "…", "activity_at": 0.0,
           "provider_key": "claude", "model_alias": "sonnet", "worker_model": "balanced",
           "worker_effort": "medium", "worker_sizing_rationale": "…",
           "worker_provider_notes": "none"}]}
```

It lists active runs, runs that ended inside the retention window, and runs in
review-blocking or durable states, newest first.

### Restart and earlier releases

- On `SIGTERM` the daemon cancels its in-flight runs (`state: Canceled`),
  stops, and removes the port file.
- Worker and reviewer providers, Claude and Codex alike, lead their own
  process groups (RR-503). Cancel and shutdown send `SIGTERM`, then `SIGKILL`
  after 5 s, to the group and to every descendant the daemon recorded while
  the provider ran. When a provider exits, whatever it left behind gets the
  same at once (2 s grace), before the run waits for its output to end. A
  descendant is signalled only while its pid, uid and start time still match.
  Because workers no longer share the daemon's group, a daemon killed without
  cleanup does not take them along.
- A daemon that died without cleanup leaves active rows behind. On the next
  start it marks each one `Stalled` with `last_error: "Worker process was no
  longer running when daemon restarted"` and an `ended_at`, logs `reconciled
  <n> stalled run(s) on startup`, and publishes nothing to the artifact ref or
  the legacy ticket. A stalled ticket can be dispatched again; ids and
  attempts continue from the ledger.
- A daemon starting over databases written by an earlier release opens them in
  place: it never lowers `PRAGMA user_version`, drops a table or changes an
  existing column, and it serves the earlier rows (runs, queue drains,
  sessions) unchanged. `tests/contract/fixtures/orchestrator/<release>/`
  holds SQL dumps captured from the previous release by
  `make_release_fixture.py`; refresh them after each release.

## Isolation

Environment variables that move every file the daemon shares with an
installed copy. Each is unset by default and the defaults are unchanged.

| Variable | Default | Moves |
|---|---|---|
| `RELAY_ORCHESTRATOR_DATA_ROOT` | `~/Library/Application Support/relay-runner/orchestrator` | the databases, `runs.json`, default workspaces; its parent is the state root (registry, notes, personal storage) |
| `RELAY_ORCHESTRATOR_RUNTIME_DIR` | `/tmp` | the port file, `voice_command_state.json`, `voice_command_authorizations.json`, `relay-sessions/`, `voice_state.sock`, `voice_bridge.sock`, `relay_recovery_*.json`. In the default `/tmp` the port file and the two sockets carry the account's uid (`relay_orchestrator-<uid>.port`, RR-574) so two accounts on one Mac never share them; an explicit runtime folder keeps the plain names |
| `RELAY_ORCHESTRATOR_PORT_FILE` | `/tmp/relay_orchestrator-<uid>.port`, or `<runtime dir>/relay_orchestrator.port` | the port file alone |
| `RELAY_ORCHESTRATOR_PORT` | `[orchestrator] port`, else 7634 | the port the daemon asks for; `0` picks a free one (RR-575) |
| `BRIDGE_CONTROL_SOCK` | `/tmp/voice_bridge-<uid>.sock`, or `<runtime dir>/voice_bridge.sock` | the bridge control socket alone |
| `RELAY_DIAGNOSTICS_DIR` | the app's diagnostics directory | support diagnostics |

`--config <path>` selects the TOML configuration; `[orchestrator]
workspace_root`, `port`, `agent` and `command` select the worktree root, the
port, the worker provider and its executable. The artifact worker prompt names
the daemon's own port file, so a worker reports to the daemon that started it.
`HOME` and `PATH` complete the sandbox: the suite sets `HOME` to an empty
directory and `PATH` to its fake `claude`, `codex` and `gh` plus the system
directories.

Two lookups bypass `PATH`. Codex is found in the ChatGPT and Codex application
bundles before `PATH`, and note metadata and General tasks take their provider
from `[general] provider` (default `codex`) and `[general] command`. An
isolated daemon must name its fake in both `[orchestrator] command` and
`[general] command`, or it launches the installed Codex CLI. Note metadata also
runs its provider with a whitelisted environment (`HOME`, `PATH`, `TMPDIR`,
locale, proxy and provider-login variables only).

## Golden files

`tests/contract/golden/orchestrator/` holds the expected JSON responses and
git commits. `RELAY_CONTRACT_UPDATE_GOLDEN=1` rewrites them from the current
daemon; review the diff before committing. Before comparison every value is
normalised by these rules, in order (`Normalizer` in
`tests/contract/orchestrator_contract_support.py`):

1. Literal paths: the sandbox root becomes `<ROOT>`, each repository
   `<REPO:name>`, the source checkout `<SOURCE>`, and `127.0.0.1:<port>`
   `127.0.0.1:<PORT>`.
2. ISO 8601 timestamps become `<TIMESTAMP>`.
3. 64-hex digests become `<SHA256:n>`, 40-hex object ids `<OID:n>`, 32-hex
   values `<HEX32:n>` and UUIDs `<UUID:n>`, numbered by first appearance in
   the file so equal values keep equal placeholders. A hex value directly after
   a word character or `-` (such as `ticket-<40 hex>`, derived from fixed
   project and ticket ids) is kept.
4. `daemon-<24 hex>` device ids become `<DEVICE>`; the 8-hex worktree hash
   `-<HASH8>-`; the 12-hex drain hash `drain-<HASH12>-`; spike follow-up ids
   (`spike-<24 hex>`, `proposal-<16 hex>`), which hash the origin repository
   path, `<SPIKE:n>` and `<PROPOSAL:n>`; session keys (`project:<16 hex>`)
   `<PROJECT:n>`.
5. Numbers under `pid`, `port`, `duration_seconds`, `elapsed_seconds`,
   `age_seconds`, `idle_seconds`, `uptime_seconds`, `worker_pid`,
   `review_pid` become `<KEY>`; numbers under keys ending `_at`, `_time` or
   `_until`, and under `timestamp`, `ts`, `deadline`, `issuedAt` and
   `registryRecordUpdatedAt`, become `<TIME>`.
6. A string under a key ending `_base64` that decodes to UTF-8 text becomes
   `base64:` followed by the decoded text, normalised by the rules above.

A golden commit is a directory: `COMMIT.json` holds the normalised message,
author and committer identities without their dates, the parent count and
every file mode; `tree/` holds every blob, normalised as text when it is UTF-8
and byte for byte otherwise. The suite's repositories commit as
`Contract Suite <suite@contract.invalid>` and its fake workers as `Scripted
Worker <worker@contract.invalid>`.

The board, artifact-run and note commits are also rebuilt without a daemon by
the Rust `relay-artifacts` crate (RR-494).
`test_orchestrator_contract_artifact_crate.py` replays each of those goldens
through the crate's test driver (`rust/relay-artifacts/examples/artifacts_driver.rs`,
or `RELAY_ARTIFACTS_DRIVER`) and compares the commit with its golden as above.
It skips when the driver is not built (`cargo test` in `rust/`) and while
goldens are being regenerated.

## Running the suite

```bash
/opt/homebrew/bin/python3 -m unittest discover -s tests/contract -p 'test_orchestrator_contract_*.py'
```

The suite runs `rust/target/debug/relay-orchestrator` (the folder is
`RELAY_RUST_BIN_DIR` when set; build it with `cargo build` in `rust/`) and
skips a case when it is missing. `RELAY_ORCHESTRATOR_CMD` replaces the daemon
command (the suite appends `--config <file>`), and
`RELAY_ARTIFACT_MIGRATION_CMD` the board migration command (default
`relay-rs artifact-migrate` from the same folder). Quote a path with a space
in it: the suite splits both like a shell. Timeouts:
`RELAY_ORCHESTRATOR_START_TIMEOUT` (30 s) and `RELAY_ORCHESTRATOR_WAIT_TIMEOUT`
(60 s).

The suite cleans up after a test process that was killed or timed out
(RR-509). Each sandbox records its root, test process and daemon (pid plus
`ps` start time) in `$TMPDIR/relay-orch-contract-registry/`, and a watchdog
stops the daemon's process group as soon as the test process goes away; a
held fake provider, in a group of its own, stops once its daemon is gone. The
first sandbox of the next run stops any registered daemon whose test process
is gone, after checking that its pid still has the recorded start time, and
removes its root. It also removes unregistered `relay-orch-contract-*` roots
older than a day, including the read-only snapshot folders the daemon leaves.

## The Rust daemon

`rust/relay-orchestrator` (RR-497) is the Rust port of this daemon:
`relay-orchestrator [--config <path>] [--print-port]`, with the same
isolation switches, port file, databases, files and artifact commits, so a
Rust and a Python daemon can take turns on one data root. It serves every
route in the index from the crates of the earlier parts (`relay-artifacts`,
`relay-store`, `relay-services`).

**Cut-over (RR-500).** The app bundle ships the release build as
`Contents/MacOS/relay-orchestrator`, and `scripts/relay-orchestrator --run`
(what the LaunchAgent runs) execs it. RR-487 removed the Python daemon
(`services/orchestrator.py`) and its `RELAY_ORCHESTRATOR_RUNTIME=python`
rollback; the goldens it recorded stay the contract, and the Rust daemon reads
the databases and files an earlier release's Python daemon left unchanged.

**Execution (RR-498).** The Rust daemon creates the worktree or spike
snapshot, launches the Claude or Codex worker with the Python daemon's
command line, follows the run to its outcome, starts the review/merge worker,
merges an accepted run, publishes `done` or a verification close-out,
progresses dependents, and cancels or marks stalled the runs in flight when
it stops or restarts. Every contract case runs against it.

The continuity agent is not ported: a continuity incident is recorded to
`continuity_incidents.jsonl` as Python records it, and is not submitted to a
recovery agent, which needs the messenger's persistent provider session.

Smaller differences, none visible to the clients:

- Support diagnostics (`orchestrator_launch` events in `RELAY_DIAGNOSTICS_DIR`)
  are not recorded yet.
- Daemon log lines that Python prints as a `dict` repr are printed as JSON.
- The Python daemon's opt-in sampling profiler (`RELAY_ORCHESTRATOR_PROFILE`)
  has no Rust counterpart.
