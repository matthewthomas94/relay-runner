//! Program status, dashboard and capture: `program_status`,
//! `program_dashboard`, `session_capture` and `_ingest_program_graph`.
//!
//! `_ingest_program_graph` re-ingests only when a board, ref, run or
//! registry input moved, or another writer touched the graph (RR-440,
//! RR-471). The Python daemon keeps that state, and the dashboard's graph
//! context, on itself; here both are kept per graph file, so a second daemon
//! in the same process (the unit tests) never reads another's.
//!
//! RR-585: "another writer touched the graph" is the graph's content
//! identity ([`GraphifyStore::content_state`]), not the graph files' stat.
//! SQLite checkpoints the WAL into the database file whenever the last
//! connection closes, so after any ingest that wrote the stat moved on its
//! own, and while worker runs kept moving `runs.db` every read re-ingested
//! every project, Git subprocesses included, in seconds. Readers that queue
//! behind one ingest also share an ingest that began after they arrived
//! rather than each running their own.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Instant;

use relay_intents::json::{Dict, Value, py_strip};
use relay_services::program::capture::{ArtifactAuthority, CaptureRequest, capture_session_review};
use relay_services::program::ingest::{
    IngestOptions, InputState, RunRows, ingest_registered_projects,
    ingest_registered_projects_tracking, registered_projects_input_state, unchanged_project_inputs,
};
use relay_services::program::with_graph;
use relay_services::program_status::{
    ProgramContext, STALE_AFTER_SECONDS, build_program_dashboard, build_program_status,
    program_context_cached,
};
use relay_store::graphify::{GraphContentState, GraphifyStore, NodeCache};

use crate::daemon::{Daemon, guard};
use crate::failure::Outcome;
use crate::request::Request;
use crate::router::{Reply, reply};

/// `_program_ingest_state`: the inputs, the graph's content and the counts
/// of the last ingest.
struct IngestState {
    inputs: InputState,
    graph: GraphContentState,
    counts: Dict,
    /// RR-585: when that ingest, or the last check that found nothing to
    /// ingest, began reading its inputs.
    checked_at: Instant,
    /// RR-585: the run rows that ingest read, so the next one rewrites only
    /// the runs that moved.
    run_rows: RunRows,
}

/// Per graph file. Holding the lock for the whole ingest is
/// `_program_ingest_lock`: one ingest at a time, so a slower one cannot
/// record newer inputs than it read.
static INGEST_STATE: LazyLock<Mutex<HashMap<PathBuf, IngestState>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

type ContextKey = (GraphContentState, Option<Vec<String>>);

/// `_program_dashboard_context`, per graph file. RR-585: one per repository
/// filter of the current graph, so the desktop board (one project) and the
/// phone (every project) do not evict each other's on every read, and the
/// nodes they were built from, so a run's heartbeat decodes only that run.
#[derive(Default)]
struct DashboardContexts {
    contexts: Vec<(ContextKey, Arc<ProgramContext>)>,
    nodes: NodeCache,
}

static DASHBOARD_CONTEXT: LazyLock<Mutex<HashMap<PathBuf, DashboardContexts>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// The most repository filters kept per graph.
const CONTEXT_FILTERS: usize = 8;

impl Daemon {
    pub fn program_status_route(&self, request: &Request) -> Outcome<Reply> {
        let query = request.query_or("query", "summary");
        let provider = request.query_first("provider");
        let limit = request.query_int("limit", 8)?;
        reply(
            200,
            self.program_status(&query, provider.as_deref(), limit)?,
        )
    }

    pub fn program_dashboard_route(&self, request: &Request) -> Outcome<Reply> {
        let provider = request.query_first("provider");
        let limit = request.query_int("limit", 0)?;
        let trigger = request.query_or("trigger", "program-board-refresh");
        let repo_paths = request.query_all("repo_path");
        let sweep = py_strip(&request.query_or("sweep", "1")).to_lowercase();
        let sweep_ready = !["0", "false", "no"].contains(&sweep.as_str());
        reply(
            200,
            self.program_dashboard(
                provider.as_deref(),
                limit,
                &trigger,
                repo_paths.as_deref(),
                sweep_ready,
            )?,
        )
    }

    pub fn session_capture_route(&self, request: &Request) -> Outcome<Reply> {
        let store = GraphifyStore::open(&self.graphify_path)?;
        let counts = ingest_registered_projects(
            &store,
            &IngestOptions {
                registry_path: self.paths.registered_projects().to_path_buf(),
                runs_db_path: Some(self.runs_db_path()),
                index_files: false,
                ..IngestOptions::default()
            },
        )?;
        let repo_path = request.get("repo_path").filter(|value| value.truthy());
        let lifecycle = match repo_path {
            Some(repo_path) => self.artifact_lifecycle(&repo_path.py_str())?,
            None => None,
        };
        if let Some(lifecycle) = &lifecycle {
            let token = request.optional_text("project_scope_token");
            lifecycle.validate_scope(token.as_deref(), None)?;
        }
        let field = |key: &str| request.get(key).cloned();
        let capture = CaptureRequest {
            repo_path: field("repo_path"),
            entries: field("entries"),
            ticket_id: field("ticket_id"),
            run_id: field("run_id"),
            provider: field("provider"),
            context: field("context"),
            capture_id: field("capture_id"),
            source: request
                .get("source")
                .filter(|value| value.truthy())
                .map_or_else(|| "session_capture".to_string(), Value::py_str),
            occurred_at: None,
        };
        let authority = lifecycle.as_ref().map(|lifecycle| ArtifactAuthority {
            store: &lifecycle.store,
            device_id: Some(self.device_id.as_str()),
        });
        let mut result = with_graph(&store, |graph| {
            capture_session_review(graph, &capture, authority.as_ref())
        })?;
        result.insert("ingest_counts", counts);
        // RR-525: an optional relay_session_key attributes the capture.
        if let Some(repo_path) = repo_path {
            self.note_presence(
                Self::request_session_key(request).as_deref(),
                &repo_path.py_str(),
                crate::presence::Source::SessionCapture,
                "recorded session notes",
            );
        }
        reply(201, result)
    }
}

impl Daemon {
    fn runs_db_path(&self) -> PathBuf {
        self.paths.data_root.join("runs.db")
    }

    /// `_ingest_program_graph()`: the ingest counts.
    fn ingest_program_graph(&self) -> Outcome<Dict> {
        ingest_graph(
            &self.graphify_path,
            self.paths.registered_projects(),
            &self.runs_db_path(),
        )
    }

    /// `program_status(query=, provider=, limit=)`.
    fn program_status(&self, query: &str, provider: Option<&str>, limit: i64) -> Outcome<Dict> {
        let store = GraphifyStore::open(&self.graphify_path)?;
        let registry_path = self.paths.registered_projects();
        let counts = self
            .program_status_flight
            .run(|| self.ingest_program_graph())?;
        if counts.get("projects").and_then(Value::py_int) == Some(0) {
            let mut result = Dict::new();
            result.insert("query", if query.is_empty() { "summary" } else { query });
            result.insert("provider", provider);
            result.insert(
                "message",
                format!(
                    "No registered projects found at {}. Activate a project by path or start a \
                     Relay bridge in a git repo, then ask again.",
                    registry_path.display()
                ),
            );
            result.insert("items", Value::List(Vec::new()));
            let mut empty = Dict::new();
            empty.insert("projects", 0);
            empty.insert("items", 0);
            result.insert("counts", empty);
            return Ok(result);
        }
        Ok(build_program_status(
            &store,
            Some(query),
            provider,
            limit,
            None,
            STALE_AFTER_SECONDS,
        )?)
    }

    /// `program_dashboard(provider=, limit=, trigger=, repo_paths=,
    /// sweep_ready=)`.
    fn program_dashboard(
        &self,
        provider: Option<&str>,
        limit: i64,
        trigger: &str,
        repo_paths: Option<&[String]>,
        sweep_ready: bool,
    ) -> Outcome<Dict> {
        if sweep_ready {
            self.program_dashboard_flight.run(|| {
                self.sweep_for_dashboard(trigger, repo_paths)?;
                self.ingest_program_graph()
            })?;
        } else {
            // RR-471: the queue-drain monitor already sweeps every project,
            // so a refresh after a board write only re-reads the graph.
            self.ingest_program_graph()?;
        }
        read_dashboard(&self.graphify_path, provider, repo_paths, limit)
    }

    /// `sweep_program_ready_tickets(trigger=, repo_paths=)`, the ready sweep
    /// the queue module owns, reached through `POST /v1/program/ready-sweep`.
    /// The repository filter rides in the body for that module to read; the
    /// Python route itself takes only `trigger`.
    fn sweep_for_dashboard(&self, trigger: &str, repo_paths: Option<&[String]>) -> Outcome<()> {
        self.sweep_program_ready_tickets(Some(trigger), repo_paths)?;
        Ok(())
    }
}

/// `_ingest_program_graph()` for one graph file: the ingest counts.
fn ingest_graph(graphify_path: &Path, registry_path: &Path, runs_db_path: &Path) -> Outcome<Dict> {
    let arrived = Instant::now();
    let store = GraphifyStore::open(graphify_path)?;
    let mut states = guard(&INGEST_STATE);
    // RR-585: an ingest that began reading after this caller arrived read
    // everything this caller would, so a queue of readers runs at most one
    // more ingest instead of one each.
    if let Some(previous) = states.get(graphify_path)
        && previous.checked_at >= arrived
    {
        return Ok(previous.counts.clone());
    }
    let checked_at = Instant::now();
    let inputs = registered_projects_input_state(registry_path, Some(runs_db_path))?;
    let graph = store.content_state()?;
    let previous = states.get_mut(graphify_path);
    let graph_unchanged =
        inputs.is_some() && previous.as_ref().is_some_and(|state| state.graph == graph);
    if graph_unchanged
        && let (Some(previous), Some(inputs)) = (previous, &inputs)
        && previous.inputs == *inputs
    {
        previous.checked_at = checked_at;
        return Ok(previous.counts.clone());
    }
    let previous = states.get_mut(graphify_path);
    let unchanged = if graph_unchanged {
        unchanged_project_inputs(
            previous.as_ref().map(|state| &state.inputs),
            inputs.as_ref(),
        )
    } else {
        None
    };
    let mut run_rows = match previous {
        Some(previous) if unchanged.is_some() => std::mem::take(&mut previous.run_rows),
        _ => RunRows::new(),
    };
    let (unchanged_repo_paths, runs_unchanged) =
        unchanged.unwrap_or_else(|| (BTreeSet::new(), false));
    #[cfg(test)]
    tests::note_ingest(graphify_path, unchanged_repo_paths.len());
    let counts = ingest_registered_projects_tracking(
        &store,
        &IngestOptions {
            registry_path: registry_path.to_path_buf(),
            runs_db_path: Some(runs_db_path.to_path_buf()),
            index_files: false,
            unchanged_repo_paths,
            runs_unchanged,
        },
        &mut run_rows,
    )?;
    match inputs {
        Some(inputs) => {
            states.insert(
                graphify_path.to_path_buf(),
                IngestState {
                    inputs,
                    graph: store.content_state()?,
                    counts: counts.clone(),
                    checked_at,
                    run_rows,
                },
            );
        }
        None => {
            states.remove(graphify_path);
        }
    }
    Ok(counts)
}

/// The dashboard from the graph as ingested, its context reused while the
/// graph and the filter are unchanged.
fn read_dashboard(
    graphify_path: &Path,
    provider: Option<&str>,
    repo_paths: Option<&[String]>,
    limit: i64,
) -> Outcome<Dict> {
    let store = GraphifyStore::open(graphify_path)?;
    let key: ContextKey = (store.content_state()?, repo_paths.map(<[String]>::to_vec));
    let context = {
        let mut contexts = guard(&DASHBOARD_CONTEXT);
        let cached = contexts.entry(graphify_path.to_path_buf()).or_default();
        match cached
            .contexts
            .iter()
            .find(|(cached_key, _)| *cached_key == key)
        {
            Some((_, context)) => context.clone(),
            None => {
                let context = Arc::new(program_context_cached(
                    &store,
                    repo_paths,
                    &mut cached.nodes,
                )?);
                cached
                    .contexts
                    .retain(|(cached_key, _)| cached_key.0 == key.0);
                if cached.contexts.len() >= CONTEXT_FILTERS {
                    cached.contexts.remove(0);
                }
                cached.contexts.push((key, context.clone()));
                context
            }
        }
    };
    Ok(build_program_dashboard(
        &store,
        provider,
        repo_paths,
        limit,
        None,
        STALE_AFTER_SECONDS,
        Some(&*context),
    )?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::process::Command;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    use relay_store::runs::{NewRun, RunsStore};

    /// Per graph file, how many registered projects each ingest reused.
    static INGESTS: LazyLock<Mutex<HashMap<PathBuf, Vec<usize>>>> =
        LazyLock::new(|| Mutex::new(HashMap::new()));

    pub(super) fn note_ingest(graphify_path: &Path, reused: usize) {
        guard(&INGESTS)
            .entry(graphify_path.to_path_buf())
            .or_default()
            .push(reused);
    }

    fn ingests(graphify_path: &Path) -> Vec<usize> {
        guard(&INGESTS)
            .get(graphify_path)
            .cloned()
            .unwrap_or_default()
    }

    /// Two registered boards about the size of the user's (RR-585): one with
    /// 30 open and 540 done tickets, one with 5 open, and a runs database of
    /// 490 runs, two of them running.
    struct Board {
        root: PathBuf,
        graph: PathBuf,
        registry: PathBuf,
        runs: PathBuf,
        repo_paths: Vec<String>,
        running: Vec<i64>,
    }

    impl Drop for Board {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn git(repo: &Path, arguments: &[&str]) {
        let status = Command::new("git")
            .arg("-C")
            .arg(repo)
            .args(arguments)
            .env("GIT_AUTHOR_NAME", "Relay Test")
            .env("GIT_AUTHOR_EMAIL", "relay@example.invalid")
            .env("GIT_COMMITTER_NAME", "Relay Test")
            .env("GIT_COMMITTER_EMAIL", "relay@example.invalid")
            .status()
            .unwrap();
        assert!(status.success(), "git {arguments:?}");
    }

    fn write_board(repo: &Path, prefix: &str, open: usize, done: usize) {
        let board = repo.join(".orchestrator");
        fs::create_dir_all(&board).unwrap();
        let statuses = ["backlog", "ready", "in_progress", "verification_blocked"];
        let body = "Work the board describes in a few sentences. ".repeat(16);
        for number in 1..=open + done {
            let status = if number <= done {
                "done"
            } else {
                statuses[number % statuses.len()]
            };
            fs::write(
                board.join(format!("{prefix}-{number}.md")),
                format!(
                    "---\nid: {prefix}-{number}\ntitle: Ticket {number}\nstatus: {status}\n\
                     priority: medium\ndepends_on: []\nrun_id: null\ncanceled: false\n---\n\
                     ## Description\n\n{body}\n"
                ),
            )
            .unwrap();
        }
        git(repo, &["init", "-q"]);
        git(repo, &["add", ".orchestrator"]);
        git(
            repo,
            &["-c", "commit.gpgsign=false", "commit", "-q", "-m", "board"],
        );
    }

    fn board(name: &str) -> Board {
        let root = std::env::temp_dir().join(format!("relay-rr585-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        let big = root.join("big");
        let small = root.join("small");
        write_board(&big, "BG", 30, 540);
        write_board(&small, "SM", 5, 0);
        let repo_paths: Vec<String> = [&big, &small]
            .iter()
            .map(|path| relay_store::sql::resolve_path(&path.to_string_lossy()))
            .collect();
        let records: Vec<String> = repo_paths
            .iter()
            .enumerate()
            .map(|(index, path)| {
                format!(
                    r#"{{"project_id": "p{index}", "display_name": "p{index}",
                    "selected_path": "{path}", "last_resolved_path": "{path}",
                    "availability": "available", "worktree_kind": "main"}}"#
                )
            })
            .collect();
        let registry = root.join("registry-v2.json");
        fs::write(
            &registry,
            format!(
                r#"{{"schema_version": 2, "active_project_id": "p0", "projects": [{}]}}"#,
                records.join(", ")
            ),
        )
        .unwrap();
        let runs = root.join("runs.db");
        let store = RunsStore::open(&runs, None).unwrap();
        let mut running = Vec::new();
        for number in 1..=490_usize {
            let state = match number {
                489 | 490 => "Running",
                _ if number % 3 == 0 => "Failed",
                _ => "Merged",
            };
            let run_id = store
                .insert(&NewRun {
                    ticket_id: format!("BG-{}", number % 570 + 1),
                    repo_path: repo_paths[0].clone(),
                    workspace_path: root.join("workspace").to_string_lossy().into_owned(),
                    branch: format!("relay/bg-{number}"),
                    state: state.to_string(),
                    provider_key: Some("claude".to_string()),
                    worker_model: Some("balanced".to_string()),
                    ..NewRun::default()
                })
                .unwrap();
            if state == "Running" {
                running.push(run_id);
            }
        }
        Board {
            graph: root.join("graphify.db"),
            root,
            registry,
            runs,
            repo_paths,
            running,
        }
    }

    impl Board {
        fn read(&self) -> Dict {
            ingest_graph(&self.graph, &self.registry, &self.runs).unwrap();
            read_dashboard(&self.graph, None, Some(&self.repo_paths), 0).unwrap()
        }

        /// Moves the running runs' activity, as a worker's heartbeat does.
        fn heartbeat(&self) {
            let store = RunsStore::open(&self.runs, None).unwrap();
            for run_id in &self.running {
                store.set_activity(*run_id, "editing a file").unwrap();
            }
        }
    }

    fn lane_ids(dashboard: &Dict, lane: &str) -> Vec<String> {
        let Some(Value::Dict(lane)) = dashboard.get(lane) else {
            return Vec::new();
        };
        let mut ids: Vec<String> = lane
            .get("items")
            .and_then(Value::as_list)
            .unwrap_or_default()
            .iter()
            .filter_map(|item| item.as_dict()?.get("ticket_id").map(Value::py_str))
            .collect();
        ids.sort();
        ids
    }

    #[test]
    fn context_keys_compare_the_graph_state_and_filter() {
        let store = GraphifyStore::open(Path::new(":memory:")).unwrap();
        let state = store.content_state().unwrap();
        let a: ContextKey = (state, None);
        let b: ContextKey = (state, Some(vec!["/repo".to_string()]));
        assert_eq!(a, (store.content_state().unwrap(), None));
        assert_ne!(a, b);
    }

    /// RR-585: closing the store checkpoints its writes into the graph file,
    /// which moved the file's stat after every ingest that wrote. The graph's
    /// identity must survive that, so a run's heartbeat re-reads the runs and
    /// reuses every unchanged project instead of re-ingesting them all.
    #[test]
    fn a_heartbeat_after_an_ingest_reuses_every_project() {
        let board = board("reuse");
        let first = board.read();
        assert_eq!(
            ingests(&board.graph),
            [0],
            "the first read ingests everything"
        );
        assert!(lane_ids(&first, "in_progress").contains(&"SM-2".to_string()));
        assert!(lane_ids(&first, "backlog").contains(&"BG-544".to_string()));
        board.read();
        assert_eq!(
            ingests(&board.graph),
            [0],
            "nothing moved, so nothing is ingested"
        );
        board.heartbeat();
        board.read();
        assert_eq!(
            ingests(&board.graph),
            [0, 2],
            "only the runs moved, so both projects are reused"
        );
    }

    /// RR-585: with two runs heart-beating, reads of every registered board
    /// without the sweep, from four readers at once as the desktop and the
    /// phone poll, never re-read a board and stay well under a second at the
    /// 95th percentile. The heartbeat is ten times a worker's. The time bound
    /// holds in an optimised build (`cargo test --release -p
    /// relay-orchestrator dashboard_reads`); an unoptimised one is too slow to
    /// time, so there only the work done is checked.
    #[test]
    fn dashboard_reads_stay_fast_while_runs_are_active() {
        let board = Arc::new(board("p95"));
        let in_progress = lane_ids(&board.read(), "in_progress");
        let stop = Arc::new(AtomicBool::new(false));
        let worker = {
            let (board, stop) = (board.clone(), stop.clone());
            std::thread::spawn(move || {
                while !stop.load(Ordering::Acquire) {
                    board.heartbeat();
                    std::thread::sleep(Duration::from_millis(500));
                }
            })
        };
        let readers: Vec<_> = (0..4)
            .map(|_| {
                let board = board.clone();
                let in_progress = in_progress.clone();
                std::thread::spawn(move || {
                    (0..10)
                        .map(|_| {
                            let started = Instant::now();
                            let dashboard = board.read();
                            let took = started.elapsed();
                            assert_eq!(lane_ids(&dashboard, "in_progress"), in_progress);
                            std::thread::sleep(Duration::from_millis(20));
                            took
                        })
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        let mut durations: Vec<Duration> = readers
            .into_iter()
            .flat_map(|reader| reader.join().unwrap())
            .collect();
        stop.store(true, Ordering::Release);
        worker.join().unwrap();
        durations.sort();
        let p95 = durations[durations.len() * 95 / 100 - 1];
        eprintln!(
            "RR-585 dashboard reads: p50 {:?}, p95 {:?}, max {:?}",
            durations[durations.len() / 2],
            p95,
            durations[durations.len() - 1]
        );
        if !cfg!(debug_assertions) {
            assert!(p95 < Duration::from_secs(1), "p95 {p95:?}");
        }
        assert!(
            ingests(&board.graph)
                .iter()
                .skip(1)
                .all(|reused| *reused == 2),
            "a heartbeat never re-reads a board: {:?}",
            ingests(&board.graph)
        );
    }
}
