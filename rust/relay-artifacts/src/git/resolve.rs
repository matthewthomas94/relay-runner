//! Which Git Relay Runner runs (RR-569). On a Mac without Apple's command
//! line developer tools, `/usr/bin/git` is a launcher that opens the "install
//! developer tools" dialog and exits non-zero, so Relay never runs it there.
//! The app (`RelayGit.swift`) applies the same order, and scripts ask
//! `relay-rs git-path`:
//!
//! 1. `RELAY_GIT`: the Git a parent process already chose, when it can run.
//! 2. The user's own Git, at or above [`MINIMUM_VERSION`]: each `git` on
//!    `RELAY_GIT_SEARCH_PATH`, or else on PATH and then in Homebrew's and
//!    /usr/local's bin folders. Apple's launcher counts only when
//!    `xcode-select -p` names a developer folder holding a real Git, and that
//!    Git runs instead of the launcher.
//! 3. Relay's own Git, shipped in the app at `Contents/Resources/git`
//!    (`RELAY_BUNDLED_GIT` names another copy, for tests and source builds).
//!
//! With none of them nothing runs: [`command`] fails instead.
//! `RELAY_XCODE_SELECT` replaces `/usr/bin/xcode-select`, so a test harness
//! can stand in for a Mac without the developer tools.

use std::ffi::OsString;
use std::io::Read;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

/// `major.minor.patch`.
pub type Version = (u32, u32, u32);

/// The oldest Git Relay runs: `rev-parse --path-format=absolute` is 2.31.
pub const MINIMUM_VERSION: Version = (2, 31, 0);
/// Apple's launcher for the developer tools' Git.
pub const APPLE_GIT_LAUNCHER: &str = "/usr/bin/git";
/// Searched after PATH: a GUI app's PATH has neither.
pub const EXTRA_DIRECTORIES: [&str; 2] = ["/opt/homebrew/bin", "/usr/local/bin"];
/// Relay's own Git, relative to the app's Contents folder.
pub const BUNDLED_IN_CONTENTS: &str = "Resources/git/bin/git";
/// What a failed [`command`] says.
pub const UNAVAILABLE: &str = "Relay Runner has no Git to run: its own copy is missing and this Mac \
     has no other usable Git. Reinstall Relay Runner.";

const VERSION_TIMEOUT: Duration = Duration::from_secs(10);
/// How long a process waits before looking again after finding no Git.
const RETRY_AFTER: Duration = Duration::from_secs(10);

/// Whose Git it is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    User,
    Relay,
}

impl Source {
    pub fn name(self) -> &'static str {
        match self {
            Self::User => "user",
            Self::Relay => "relay",
        }
    }
}

/// The Git to run.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Resolved {
    pub path: PathBuf,
    pub source: Source,
}

impl Resolved {
    /// The folder to put first on PATH so `git` by name finds this Git. Only
    /// Relay's own: its folder holds nothing but Git, where the user's may
    /// be /usr/bin or the developer tools' bin with many other tools.
    pub fn path_entry(&self) -> Option<&Path> {
        match self.source {
            Source::Relay => self.path.parent(),
            Source::User => None,
        }
    }
}

/// What resolving reads, so a test can stand in for a Mac.
pub trait Host {
    fn var(&self, key: &str) -> Option<OsString>;
    fn is_executable(&self, path: &Path) -> bool;
    /// The path with symlinks resolved, when it exists.
    fn canonical(&self, path: &Path) -> Option<PathBuf>;
    /// The active developer folder (`DEVELOPER_DIR`, else `xcode-select -p`).
    fn developer_dir(&self) -> Option<PathBuf>;
    /// `<git> --version`, when it runs and answers.
    fn version(&self, git: &Path) -> Option<Version>;
    /// The running executable's folder (Contents/MacOS in the app).
    fn executable_dir(&self) -> Option<PathBuf>;
}

/// `git version 2.39.5 (Apple Git-154)` → `(2, 39, 5)`.
pub fn parse_version(text: &str) -> Option<Version> {
    let rest = text.trim().strip_prefix("git version ")?;
    let mut numbers = rest
        .split(|character: char| !character.is_ascii_digit() && character != '.')
        .next()?
        .split('.')
        .map(|part| part.parse::<u32>().ok());
    let major = numbers.next()??;
    let minor = numbers.next().flatten().unwrap_or(0);
    let patch = numbers.next().flatten().unwrap_or(0);
    Some((major, minor, patch))
}

fn non_empty(value: Option<OsString>) -> Option<OsString> {
    value.filter(|value| !value.is_empty())
}

/// Where Relay's own Git is.
fn bundled(host: &dyn Host) -> Option<PathBuf> {
    if let Some(path) = non_empty(host.var("RELAY_BUNDLED_GIT")) {
        return Some(PathBuf::from(path));
    }
    let contents = host.executable_dir()?.parent()?.to_path_buf();
    Some(contents.join(BUNDLED_IN_CONTENTS))
}

/// The Git to run for `candidate` without starting Apple's launcher: the
/// candidate itself, or the developer folder's Git in the launcher's place.
fn runnable(
    host: &dyn Host,
    candidate: &Path,
    real: &Path,
    developer: &mut Option<Option<PathBuf>>,
) -> Option<PathBuf> {
    if real != Path::new(APPLE_GIT_LAUNCHER) {
        return Some(candidate.to_path_buf());
    }
    let folder = developer
        .get_or_insert_with(|| host.developer_dir())
        .clone()?;
    let git = folder.join("usr/bin/git");
    host.is_executable(&git).then_some(git)
}

/// The resolution order in the module comment.
pub fn resolve_with(host: &dyn Host) -> Option<Resolved> {
    let bundled = bundled(host);
    let bundled_real = bundled.as_deref().and_then(|path| host.canonical(path));
    let source_of = |real: Option<&PathBuf>| {
        if real.is_some() && real == bundled_real.as_ref() {
            Source::Relay
        } else {
            Source::User
        }
    };
    let mut developer: Option<Option<PathBuf>> = None;

    if let Some(chosen) = non_empty(host.var("RELAY_GIT")).map(PathBuf::from)
        && host.is_executable(&chosen)
        && let Some(real) = host.canonical(&chosen)
        && let Some(path) = runnable(host, &chosen, &real, &mut developer)
    {
        let source = source_of(Some(&real));
        return Some(Resolved { path, source });
    }

    let directories: Vec<PathBuf> = match non_empty(host.var("RELAY_GIT_SEARCH_PATH")) {
        Some(search) => std::env::split_paths(&search).collect(),
        None => {
            let path = host.var("PATH").unwrap_or_default();
            std::env::split_paths(&path)
                .chain(EXTRA_DIRECTORIES.iter().map(PathBuf::from))
                .collect()
        }
    };
    let mut seen: Vec<PathBuf> = Vec::new();
    for directory in directories {
        if directory.as_os_str().is_empty() {
            continue;
        }
        let candidate = directory.join("git");
        if !host.is_executable(&candidate) {
            continue;
        }
        let Some(real) = host.canonical(&candidate) else {
            continue;
        };
        if seen.contains(&real) {
            continue;
        }
        seen.push(real.clone());
        // Relay's own copy comes last, after every Git of the user's.
        if Some(&real) == bundled_real.as_ref() {
            continue;
        }
        let Some(path) = runnable(host, &candidate, &real, &mut developer) else {
            continue;
        };
        if host
            .version(&path)
            .is_some_and(|version| version >= MINIMUM_VERSION)
        {
            return Some(Resolved {
                path,
                source: Source::User,
            });
        }
    }

    let bundled = bundled?;
    host.is_executable(&bundled).then_some(Resolved {
        path: bundled,
        source: Source::Relay,
    })
}

/// This Mac, as the running process sees it.
pub struct SystemHost;

fn wait_output(mut child: std::process::Child, timeout: Duration) -> Option<(bool, String)> {
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                let mut text = String::new();
                if let Some(mut stdout) = child.stdout.take() {
                    let _ = stdout.read_to_string(&mut text);
                }
                return Some((status.success(), text));
            }
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(5)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

fn probe(program: &Path, arguments: &[&str]) -> Option<String> {
    let child = Command::new(program)
        .args(arguments)
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    // Both answers are one short line, well inside a pipe's buffer.
    let (success, text) = wait_output(child, VERSION_TIMEOUT)?;
    success.then_some(text)
}

impl Host for SystemHost {
    fn var(&self, key: &str) -> Option<OsString> {
        std::env::var_os(key)
    }

    fn is_executable(&self, path: &Path) -> bool {
        std::fs::metadata(path)
            .is_ok_and(|metadata| metadata.is_file() && metadata.permissions().mode() & 0o111 != 0)
    }

    fn canonical(&self, path: &Path) -> Option<PathBuf> {
        std::fs::canonicalize(path).ok()
    }

    fn developer_dir(&self) -> Option<PathBuf> {
        if let Some(folder) = non_empty(self.var("DEVELOPER_DIR")) {
            return Some(PathBuf::from(folder));
        }
        let xcode_select = non_empty(self.var("RELAY_XCODE_SELECT"))
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/usr/bin/xcode-select"));
        let text = probe(&xcode_select, &["-p"])?;
        let folder = text.trim();
        (!folder.is_empty()).then(|| PathBuf::from(folder))
    }

    fn version(&self, git: &Path) -> Option<Version> {
        parse_version(&probe(git, &["--version"])?)
    }

    fn executable_dir(&self) -> Option<PathBuf> {
        let executable = std::env::current_exe().ok()?;
        let executable = std::fs::canonicalize(&executable).unwrap_or(executable);
        executable.parent().map(Path::to_path_buf)
    }
}

struct Cache {
    resolved: Option<Resolved>,
    checked: Option<Instant>,
}

static CACHE: Mutex<Cache> = Mutex::new(Cache {
    resolved: None,
    checked: None,
});

/// The Git this process runs, resolved once and checked again only when it
/// has gone (an app update replacing the bundle keeps its path). Finding
/// none is remembered for a few seconds so callers do not probe in a loop.
pub fn resolved() -> Option<Resolved> {
    let mut cache = CACHE.lock().unwrap_or_else(PoisonError::into_inner);
    match &cache.resolved {
        Some(found) if SystemHost.is_executable(&found.path) => return Some(found.clone()),
        None if cache
            .checked
            .is_some_and(|checked| checked.elapsed() < RETRY_AFTER) =>
        {
            return None;
        }
        _ => {}
    }
    cache.resolved = resolve_with(&SystemHost);
    cache.checked = Some(Instant::now());
    cache.resolved.clone()
}

/// A `Command` for the resolved Git, or `NotFound` without running anything.
pub fn command() -> std::io::Result<Command> {
    resolved()
        .map(|git| Command::new(git.path))
        .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::NotFound, UNAVAILABLE))
}

/// `path` with `entry` first, unless it already is.
pub fn path_with_entry(entry: &Path, path: &str) -> String {
    let entry = entry.to_string_lossy();
    if path.split(':').next() == Some(entry.as_ref()) {
        return path.to_string();
    }
    if path.is_empty() {
        entry.into_owned()
    } else {
        format!("{entry}:{path}")
    }
}

/// What a process Relay starts needs so its own `git` by name (agents run
/// Git too) finds this Git: `RELAY_GIT`, and PATH with Relay's Git first
/// when that is the one.
pub fn child_environment_for(git: &Resolved, path: &str) -> Vec<(String, String)> {
    let mut environment = vec![(
        "RELAY_GIT".to_string(),
        git.path.to_string_lossy().into_owned(),
    )];
    if let Some(entry) = git.path_entry() {
        environment.push(("PATH".to_string(), path_with_entry(entry, path)));
    }
    environment
}

/// [`child_environment_for`] the resolved Git and this process's PATH;
/// empty without a Git.
pub fn child_environment() -> Vec<(String, String)> {
    let path = std::env::var("PATH").unwrap_or_default();
    resolved()
        .map(|git| child_environment_for(&git, &path))
        .unwrap_or_default()
}

/// `relay-rs git-path`: the resolved Git on the first line, and on the
/// second the folder to put first on PATH (empty for the user's own Git).
/// Exit 1 with the reason when there is none.
pub fn cli_main(arguments: &[String]) -> u8 {
    if !arguments.is_empty() {
        eprintln!("usage: relay-rs git-path");
        return 2;
    }
    match resolved() {
        Some(git) => {
            println!("{}", git.path.display());
            println!(
                "{}",
                git.path_entry()
                    .map(|entry| entry.display().to_string())
                    .unwrap_or_default()
            );
            0
        }
        None => {
            eprintln!("[relay-rs] {UNAVAILABLE}");
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::BTreeMap;

    /// A Mac on paper: which files run, where symlinks lead, what each Git
    /// answers, and a log of every program the resolver started.
    #[derive(Default)]
    struct FakeMac {
        vars: BTreeMap<&'static str, String>,
        executables: Vec<&'static str>,
        links: BTreeMap<&'static str, &'static str>,
        versions: BTreeMap<&'static str, Version>,
        developer: Option<&'static str>,
        executable_dir: Option<&'static str>,
        ran: RefCell<Vec<String>>,
    }

    impl FakeMac {
        fn with_var(mut self, key: &'static str, value: &str) -> Self {
            self.vars.insert(key, value.to_string());
            self
        }

        fn with_git(mut self, path: &'static str, version: Version) -> Self {
            self.executables.push(path);
            self.versions.insert(path, version);
            self
        }

        /// Apple's launcher, which opens the install dialog when run.
        fn with_launcher(mut self) -> Self {
            self.executables.push(APPLE_GIT_LAUNCHER);
            self
        }

        fn with_bundle(mut self) -> Self {
            self.executable_dir = Some("/Applications/Relay Runner.app/Contents/MacOS");
            self.executables
                .push("/Applications/Relay Runner.app/Contents/Resources/git/bin/git");
            self
        }

        fn ran(&self) -> Vec<String> {
            self.ran.borrow().clone()
        }
    }

    impl Host for FakeMac {
        fn var(&self, key: &str) -> Option<OsString> {
            self.vars.get(key).map(OsString::from)
        }

        fn is_executable(&self, path: &Path) -> bool {
            self.executables
                .iter()
                .any(|known| Path::new(known) == path)
        }

        fn canonical(&self, path: &Path) -> Option<PathBuf> {
            let text = path.to_str()?;
            let target = self.links.get(text).copied().unwrap_or(text);
            self.is_executable(Path::new(target))
                .then(|| PathBuf::from(target))
        }

        fn developer_dir(&self) -> Option<PathBuf> {
            self.ran.borrow_mut().push("xcode-select -p".to_string());
            self.developer.map(PathBuf::from)
        }

        fn version(&self, git: &Path) -> Option<Version> {
            let text = git.to_str()?.to_string();
            self.ran.borrow_mut().push(format!("{text} --version"));
            assert_ne!(text, APPLE_GIT_LAUNCHER, "ran Apple's launcher");
            self.versions.get(text.as_str()).copied()
        }

        fn executable_dir(&self) -> Option<PathBuf> {
            self.executable_dir.map(PathBuf::from)
        }
    }

    const BUNDLED: &str = "/Applications/Relay Runner.app/Contents/Resources/git/bin/git";
    const CLT_GIT: &str = "/Library/Developer/CommandLineTools/usr/bin/git";
    const GUI_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin";

    fn relay(path: &str) -> Option<Resolved> {
        Some(Resolved {
            path: PathBuf::from(path),
            source: Source::Relay,
        })
    }

    fn user(path: &str) -> Option<Resolved> {
        Some(Resolved {
            path: PathBuf::from(path),
            source: Source::User,
        })
    }

    #[test]
    fn a_base_mac_uses_relays_git_and_never_runs_the_launcher() {
        let mac = FakeMac::default()
            .with_var("PATH", GUI_PATH)
            .with_launcher()
            .with_bundle();
        assert_eq!(resolve_with(&mac), relay(BUNDLED));
        assert_eq!(mac.ran(), ["xcode-select -p"]);
    }

    #[test]
    fn the_launcher_counts_only_through_a_developer_folder_with_git() {
        let mut mac = FakeMac::default()
            .with_var("PATH", GUI_PATH)
            .with_launcher()
            .with_git(CLT_GIT, (2, 39, 5))
            .with_bundle();
        mac.developer = Some("/Library/Developer/CommandLineTools");
        assert_eq!(resolve_with(&mac), user(CLT_GIT));
        assert_eq!(
            mac.ran(),
            ["xcode-select -p", &format!("{CLT_GIT} --version")]
        );

        // xcode-select names a folder whose Git is gone: still the stub.
        let mut stale = FakeMac::default()
            .with_var("PATH", GUI_PATH)
            .with_launcher()
            .with_bundle();
        stale.developer = Some("/Applications/Xcode.app/Contents/Developer");
        assert_eq!(resolve_with(&stale), relay(BUNDLED));
    }

    #[test]
    fn a_link_to_the_launcher_is_the_launcher() {
        let mut mac = FakeMac::default()
            .with_var("PATH", "/usr/local/bin:/usr/bin")
            .with_launcher()
            .with_bundle();
        mac.executables.push("/usr/local/bin/git");
        mac.links.insert("/usr/local/bin/git", APPLE_GIT_LAUNCHER);
        assert_eq!(resolve_with(&mac), relay(BUNDLED));
        assert_eq!(mac.ran(), ["xcode-select -p"]);
    }

    #[test]
    fn the_users_git_comes_first_in_path_order_then_homebrew() {
        let mac = FakeMac::default()
            .with_var("PATH", "/Users/me/bin:/usr/bin")
            .with_git("/Users/me/bin/git", (2, 50, 0))
            .with_git("/opt/homebrew/bin/git", (2, 56, 1))
            .with_bundle();
        assert_eq!(resolve_with(&mac), user("/Users/me/bin/git"));

        // Not on a GUI app's PATH, but found where Homebrew installs it.
        let homebrew = FakeMac::default()
            .with_var("PATH", GUI_PATH)
            .with_launcher()
            .with_git("/opt/homebrew/bin/git", (2, 56, 1))
            .with_bundle();
        assert_eq!(resolve_with(&homebrew), user("/opt/homebrew/bin/git"));
    }

    #[test]
    fn a_git_too_old_or_broken_is_passed_over_for_relays() {
        let mut mac = FakeMac::default()
            .with_var("PATH", "/usr/local/bin:/usr/bin")
            .with_git("/usr/local/bin/git", (2, 30, 9))
            .with_bundle();
        mac.executables.push("/opt/homebrew/bin/git"); // answers nothing
        assert_eq!(resolve_with(&mac), relay(BUNDLED));
        assert!(
            mac.ran()
                .contains(&"/usr/local/bin/git --version".to_string())
        );
        assert_eq!(parse_version("git version 2.31.0"), Some(MINIMUM_VERSION));
    }

    #[test]
    fn relays_git_on_path_is_still_relays_and_still_last() {
        let mac = FakeMac::default()
            .with_var(
                "PATH",
                "/Applications/Relay Runner.app/Contents/Resources/git/bin:/opt/homebrew/bin",
            )
            .with_git("/opt/homebrew/bin/git", (2, 56, 1))
            .with_bundle();
        assert_eq!(resolve_with(&mac), user("/opt/homebrew/bin/git"));
        assert!(
            !mac.ran()
                .iter()
                .any(|line| line.starts_with("/Applications/"))
        );
    }

    #[test]
    fn a_parents_choice_is_trusted_without_probing() {
        let mac = FakeMac::default()
            .with_var("RELAY_GIT", BUNDLED)
            .with_var("PATH", "/opt/homebrew/bin")
            .with_git("/opt/homebrew/bin/git", (2, 56, 1))
            .with_bundle();
        assert_eq!(resolve_with(&mac), relay(BUNDLED));
        assert!(mac.ran().is_empty());

        // A choice that no longer runs (the app moved) is resolved again.
        let moved = FakeMac::default()
            .with_var(
                "RELAY_GIT",
                "/Volumes/Old/Relay Runner.app/Contents/Resources/git/bin/git",
            )
            .with_var("PATH", GUI_PATH)
            .with_bundle();
        assert_eq!(resolve_with(&moved), relay(BUNDLED));

        // The launcher handed down is still only the developer folder's Git.
        let launcher = FakeMac::default()
            .with_var("RELAY_GIT", APPLE_GIT_LAUNCHER)
            .with_var("PATH", GUI_PATH)
            .with_launcher()
            .with_bundle();
        assert_eq!(resolve_with(&launcher), relay(BUNDLED));
    }

    #[test]
    fn the_harness_search_path_and_bundle_override_stand_in_for_a_base_mac() {
        let mac = FakeMac::default()
            .with_var("PATH", "/tmp/stubs:/usr/bin")
            .with_var("RELAY_GIT_SEARCH_PATH", "/usr/bin")
            .with_var("RELAY_BUNDLED_GIT", "/tmp/relay-git/bin/git")
            .with_git("/tmp/stubs/git", (9, 9, 9))
            .with_git("/tmp/relay-git/bin/git", (2, 56, 1))
            .with_launcher();
        assert_eq!(resolve_with(&mac), relay("/tmp/relay-git/bin/git"));
        assert_eq!(mac.ran(), ["xcode-select -p"]);
    }

    #[test]
    fn nothing_usable_resolves_to_nothing() {
        let mac = FakeMac::default()
            .with_var("PATH", GUI_PATH)
            .with_launcher();
        assert_eq!(resolve_with(&mac), None);
        assert_eq!(mac.ran(), ["xcode-select -p"]);
    }

    #[test]
    fn versions_parse_from_each_kind_of_git() {
        assert_eq!(
            parse_version("git version 2.39.5 (Apple Git-154)\n"),
            Some((2, 39, 5))
        );
        assert_eq!(parse_version("git version 2.56.1"), Some((2, 56, 1)));
        assert_eq!(
            parse_version("git version 2.45.2.windows.1"),
            Some((2, 45, 2))
        );
        assert_eq!(parse_version("git version 3.0"), Some((3, 0, 0)));
        assert_eq!(
            parse_version("xcode-select: note: no developer tools"),
            None
        );
    }

    #[test]
    fn only_relays_git_goes_first_on_path() {
        let relay_git = relay(BUNDLED).unwrap();
        assert_eq!(
            child_environment_for(&relay_git, GUI_PATH),
            [
                ("RELAY_GIT".to_string(), BUNDLED.to_string()),
                (
                    "PATH".to_string(),
                    format!("/Applications/Relay Runner.app/Contents/Resources/git/bin:{GUI_PATH}")
                ),
            ]
        );
        let already =
            format!("/Applications/Relay Runner.app/Contents/Resources/git/bin:{GUI_PATH}");
        assert_eq!(child_environment_for(&relay_git, &already)[1].1, already);
        assert_eq!(
            child_environment_for(&user(CLT_GIT).unwrap(), GUI_PATH),
            [("RELAY_GIT".to_string(), CLT_GIT.to_string())]
        );
    }
}
