//! The subscription-only launch gate for Claude Code, as
//! `services/claude_subscription.py` decides it: the child environment, every
//! Claude settings file that applies, the active Anthropic profile and
//! `claude auth status --json`. Only a positive subscription result is ready.
//! Messages name variables and settings files, never credential values.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use relay_intents::json::{self, Dict, Value, py_strip};

const SUBSCRIPTION_TYPES: [&str; 4] = ["pro", "max", "team", "enterprise"];
const FIRST_PARTY_BASE_URLS: [&str; 2] =
    ["https://api.anthropic.com", "https://api.anthropic.com/"];
pub const METERED_ENVIRONMENT: [&str; 9] = [
    "ANTHROPIC_API_KEY",
    "ANTHROPIC_AUTH_TOKEN",
    "ANTHROPIC_PROFILE",
    "ANTHROPIC_FEDERATION_RULE_ID",
    "CLAUDE_CODE_USE_BEDROCK",
    "CLAUDE_CODE_USE_VERTEX",
    "CLAUDE_CODE_USE_FOUNDRY",
    "AWS_BEARER_TOKEN_BEDROCK",
    "ANTHROPIC_FOUNDRY_API_KEY",
];
/// How long one `claude auth status` may take. It usually answers in under
/// a second, but with several Claude processes and builds running it has
/// been seen to stall for over 30 seconds before answering correctly (RR-581).
const STATUS_TIMEOUT: Duration = Duration::from_secs(30);
/// The pauses before each retry of a status query that gave no answer.
const STATUS_RETRY_BACKOFF: [Duration; 2] = [Duration::from_secs(1), Duration::from_secs(3)];
const SIGN_IN: &str =
    "Run `claude auth login` and sign in with your Claude.ai subscription account.";
const THEN_SIGN_IN: &str =
    "then run `claude auth login` and sign in with your Claude.ai subscription account.";
const MANAGED_SETTINGS: &str = "/Library/Application Support/ClaudeCode/managed-settings.json";

#[derive(Debug, PartialEq)]
pub struct Readiness {
    pub state: &'static str,
    pub reason: &'static str,
    pub message: String,
}

impl Readiness {
    pub fn ready(&self) -> bool {
        self.state == "verified"
    }
}

fn verified() -> Readiness {
    Readiness {
        state: "verified",
        reason: "subscription",
        message: "Claude is using your Claude subscription.".to_string(),
    }
}

fn blocked(reason: &'static str, detail: &str) -> Readiness {
    Readiness {
        state: "blocked",
        reason,
        message: format!("Relay Runner only uses your Claude subscription. {detail}"),
    }
}

fn unverified(reason: &'static str, detail: &str) -> Readiness {
    Readiness {
        state: "unverified",
        reason,
        message: format!(
            "Relay Runner couldn't confirm Claude is using your Claude subscription. {detail}"
        ),
    }
}

/// The environment a launch sees, as JSON-like values.
pub type Environment = BTreeMap<String, Value>;

pub fn environment_from_os(environment: &BTreeMap<OsString, OsString>) -> Environment {
    environment
        .iter()
        .map(|(key, value)| {
            (
                key.to_string_lossy().into_owned(),
                Value::Str(value.to_string_lossy().into_owned()),
            )
        })
        .collect()
}

fn is_set(name: &str, value: Option<&Value>) -> bool {
    let text = match value {
        None | Some(Value::Null) => String::new(),
        Some(value) => py_strip(&value.py_str()).to_string(),
    };
    if text.is_empty() {
        return false;
    }
    if name.starts_with("CLAUDE_CODE_USE_") {
        return !matches!(text.to_lowercase().as_str(), "0" | "false" | "no" | "off");
    }
    true
}

fn metered_names(get: impl Fn(&str) -> Option<Value>) -> Vec<&'static str> {
    let mut names: Vec<&'static str> = METERED_ENVIRONMENT
        .into_iter()
        .filter(|name| is_set(name, get(name).as_ref()))
        .collect();
    let base_url = get("ANTHROPIC_BASE_URL")
        .filter(Value::truthy)
        .map(|value| py_strip(&value.py_str()).to_string())
        .unwrap_or_default();
    if !base_url.is_empty() && !FIRST_PARTY_BASE_URLS.contains(&base_url.as_str()) {
        names.push("ANTHROPIC_BASE_URL");
    }
    names
}

/// `evaluate`: the decision from the environment, settings and CLI status.
pub fn evaluate(
    environment: &Environment,
    settings: &[(String, Dict)],
    auth_status: Result<&Dict, &str>,
    active_profile: Option<&str>,
) -> Readiness {
    let names = metered_names(|name| environment.get(name).cloned());
    if !names.is_empty() {
        return blocked(
            "metered_environment",
            &format!(
                "{} would route Claude away from your subscription. Remove it from your shell profile and the Relay Runner environment, then start again.",
                names.join(", ")
            ),
        );
    }
    for (label, document) in settings {
        if document.truthy("apiKeyHelper").is_some() {
            return blocked(
                "api_key_helper",
                &format!(
                    "apiKeyHelper in {label} would supply an API key. Remove it, then start again."
                ),
            );
        }
        if document.string("forceLoginMethod").to_lowercase() == "console" {
            return blocked(
                "console_login",
                &format!(
                    "forceLoginMethod in {label} requires Console (API) sign-in. Remove it, then start again."
                ),
            );
        }
        if let Some(env) = document.get("env").and_then(Value::as_dict) {
            let names = metered_names(|name| env.get(name).cloned());
            if !names.is_empty() {
                return blocked(
                    "metered_settings",
                    &format!(
                        "{} in the env of {label} would route Claude away from your subscription. Remove it, then start again.",
                        names.join(", ")
                    ),
                );
            }
        }
    }
    if active_profile == Some("oidc_federation") {
        return blocked(
            "federation_profile",
            "The active Anthropic profile uses workload identity federation, which Claude uses before your subscription login. Deactivate it, then start again.",
        );
    }
    let status = match auth_status {
        Ok(status) => status,
        Err(failure) => {
            return Readiness {
                state: "unverified",
                reason: "status_check_failed",
                message: format!(
                    "Relay Runner couldn't check your Claude sign-in: {failure}. This is not a sign-in problem; try again in a moment."
                ),
            };
        }
    };
    if status.truthy("loggedIn").is_none() {
        return unverified("not_logged_in", SIGN_IN);
    }
    let method = status.string("authMethod");
    let provider = status.string("apiProvider");
    if method == "third_party" || provider != "firstParty" {
        return blocked(
            "third_party",
            &format!(
                "Claude is configured for a cloud provider route. Remove that configuration, {THEN_SIGN_IN}"
            ),
        );
    }
    if status.truthy("apiKeySource").is_some() || method == "api_key" || method == "api_key_helper"
    {
        return blocked(
            "api_key",
            &format!(
                "Claude would use an API key instead of your subscription login. Remove the key, {THEN_SIGN_IN}"
            ),
        );
    }
    let subscription = status.string("subscriptionType").to_lowercase();
    if SUBSCRIPTION_TYPES.contains(&subscription.as_str())
        && (method == "claude.ai" || method == "oauth_token")
    {
        return verified();
    }
    if method == "oauth_token" {
        return unverified(
            "oauth_token_unverified",
            &format!(
                "Claude is using a long-lived OAuth token (such as CLAUDE_CODE_OAUTH_TOKEN) and doesn't report which plan it belongs to. Unset it, {THEN_SIGN_IN}"
            ),
        );
    }
    if method == "claude.ai" {
        return blocked(
            "no_subscription",
            &format!(
                "The signed-in Claude account has no Pro, Max, Team or Enterprise subscription. {SIGN_IN}"
            ),
        );
    }
    unverified("unknown_route", SIGN_IN)
}

fn env_str(environment: &Environment, name: &str) -> Option<String> {
    environment
        .get(name)
        .filter(|value| value.truthy())
        .map(Value::py_str)
}

fn home(environment: &Environment) -> String {
    env_str(environment, "HOME")
        .or_else(|| std::env::var("HOME").ok())
        .unwrap_or_else(|| "/".to_string())
}

fn read_object(path: &Path) -> Option<Dict> {
    let text = std::fs::read_to_string(path).ok()?;
    match json::parse(&text)? {
        Value::Dict(document) => Some(document),
        _ => None,
    }
}

/// `settings_documents`: every Claude settings file that can change the route.
pub fn settings_documents(
    cwd: &str,
    environment: &Environment,
    managed: &Path,
) -> Vec<(String, Dict)> {
    let config_dir = env_str(environment, "CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| Path::new(&home(environment)).join(".claude"));
    let project = Path::new(cwd).join(".claude");
    let candidates = [
        (
            managed.to_string_lossy().into_owned(),
            managed.to_path_buf(),
        ),
        (
            "user settings".to_string(),
            config_dir.join("settings.json"),
        ),
        (
            project.join("settings.json").to_string_lossy().into_owned(),
            project.join("settings.json"),
        ),
        (
            project
                .join("settings.local.json")
                .to_string_lossy()
                .into_owned(),
            project.join("settings.local.json"),
        ),
    ];
    candidates
        .into_iter()
        .filter_map(|(label, path)| read_object(&path).map(|document| (label, document)))
        .collect()
}

/// `active_profile_type`: the auth type of the active Anthropic profile.
pub fn active_profile_type(environment: &Environment) -> Option<String> {
    let config_dir = env_str(environment, "ANTHROPIC_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            Path::new(&home(environment))
                .join(".config")
                .join("anthropic")
        });
    let name = std::fs::read_to_string(config_dir.join("active_config"))
        .map(|text| py_strip(&text).to_string())
        .ok()
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "default".to_string());
    let document = read_object(&config_dir.join("configs").join(format!("{name}.json")))?;
    let authentication = document.get("authentication")?.as_dict()?;
    Some(authentication.get("type")?.py_str())
}

/// `auth_status`: `claude auth status --json` with the launch's environment,
/// or why it gave no status (never its output, which names the account).
pub fn auth_status(
    prefix: &[String],
    environment: &BTreeMap<OsString, OsString>,
    cwd: &str,
    timeout: Duration,
) -> Result<Dict, String> {
    let mut child = Command::new(&prefix[0])
        .args(&prefix[1..])
        .args(["auth", "status", "--json"])
        .current_dir(cwd)
        .env_clear()
        .envs(environment)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|error| format!("`claude auth status` couldn't start ({error})"))?;
    let mut stdout = child.stdout.take().expect("stdout is piped");
    let reader = thread::spawn(move || {
        let mut text = String::new();
        stdout.read_to_string(&mut text).map(|_| text)
    });
    let deadline = Instant::now() + timeout;
    let exit = loop {
        match child.try_wait() {
            Ok(Some(exit)) => break exit,
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(10)),
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(format!(
                    "`claude auth status` didn't answer within {} seconds",
                    timeout.as_secs_f64()
                ));
            }
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(format!(
                    "`claude auth status` couldn't be waited on ({error})"
                ));
            }
        }
    };
    let text = match reader.join() {
        Ok(Ok(text)) => text,
        _ => return Err("`claude auth status` output couldn't be read".to_string()),
    };
    match json::parse(&text) {
        Some(Value::Dict(status)) => Ok(status),
        _ => Err(match exit.code() {
            Some(code) => {
                format!("`claude auth status` exited with status {code} without a JSON status")
            }
            None => "`claude auth status` was stopped by a signal".to_string(),
        }),
    }
}

/// Queries the status until one answers, pausing between attempts: a stall
/// or garbled reply is retried, while any answer, signed out included, is final.
fn auth_status_with_retries(
    mut query: impl FnMut() -> Result<Dict, String>,
    mut pause: impl FnMut(Duration),
) -> Result<Dict, String> {
    let mut failures = Vec::new();
    for backoff in STATUS_RETRY_BACKOFF.iter().map(Some).chain([None]) {
        match query() {
            Ok(status) => return Ok(status),
            Err(failure) => {
                eprintln!("[relay] Claude subscription check: {failure}");
                failures.push(failure);
            }
        }
        if let Some(backoff) = backoff {
            pause(*backoff);
        }
    }
    Err(format!(
        "{} (tried {} times)",
        failures.pop().unwrap_or_default(),
        STATUS_RETRY_BACKOFF.len() + 1
    ))
}

/// `check`: the gate for a Relay-owned Claude launch.
pub fn check(
    prefix: &[String],
    cwd: &str,
    environment: &BTreeMap<OsString, OsString>,
) -> Readiness {
    let values = environment_from_os(environment);
    let status = auth_status_with_retries(
        || auth_status(prefix, environment, cwd, STATUS_TIMEOUT),
        thread::sleep,
    );
    evaluate(
        &values,
        &settings_documents(cwd, &values, Path::new(MANAGED_SETTINGS)),
        status.as_ref().map_err(String::as_str),
        active_profile_type(&values).as_deref(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dict(text: &str) -> Dict {
        json::parse(text).unwrap().as_dict().unwrap().clone()
    }

    fn environment(pairs: &[(&str, &str)]) -> Environment {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), Value::from(*v)))
            .collect()
    }

    const SUBSCRIBED: &str = r#"{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "Max"}"#;

    #[test]
    fn a_signed_in_subscription_is_ready() {
        let status = dict(SUBSCRIBED);
        assert!(evaluate(&environment(&[]), &[], Ok(&status), None).ready());
        let token =
            dict(r#"{"loggedIn": true, "authMethod": "oauth_token", "apiProvider": "firstParty"}"#);
        assert_eq!(
            evaluate(&environment(&[]), &[], Ok(&token), None).reason,
            "oauth_token_unverified"
        );
    }

    #[test]
    fn metered_routes_are_blocked_by_name() {
        let status = dict(SUBSCRIBED);
        let blocked = evaluate(
            &environment(&[
                ("ANTHROPIC_API_KEY", "x"),
                ("CLAUDE_CODE_USE_VERTEX", "off"),
                ("ANTHROPIC_BASE_URL", "https://gateway.example"),
            ]),
            &[],
            Ok(&status),
            None,
        );
        assert_eq!(blocked.reason, "metered_environment");
        assert_eq!(
            blocked.message,
            "Relay Runner only uses your Claude subscription. ANTHROPIC_API_KEY, ANTHROPIC_BASE_URL would route Claude away from your subscription. Remove it from your shell profile and the Relay Runner environment, then start again."
        );
        let settings = vec![(
            "user settings".to_string(),
            dict(r#"{"env": {"CLAUDE_CODE_USE_BEDROCK": true}}"#),
        )];
        assert_eq!(
            evaluate(&environment(&[]), &settings, Ok(&status), None).reason,
            "metered_settings"
        );
        let helper = vec![(
            "user settings".to_string(),
            dict(r#"{"apiKeyHelper": "/bin/key"}"#),
        )];
        assert_eq!(
            evaluate(&environment(&[]), &helper, Ok(&status), None).reason,
            "api_key_helper"
        );
        assert_eq!(
            evaluate(&environment(&[]), &[], Ok(&status), Some("oidc_federation")).reason,
            "federation_profile"
        );
    }

    #[test]
    fn an_unreadable_or_signed_out_status_is_unverified() {
        let signed_out = dict(r#"{"loggedIn": false}"#);
        let readiness = evaluate(&environment(&[]), &[], Ok(&signed_out), None);
        assert_eq!(
            (readiness.state, readiness.reason),
            ("unverified", "not_logged_in")
        );
        let free =
            dict(r#"{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"}"#);
        assert_eq!(
            evaluate(&environment(&[]), &[], Ok(&free), None).reason,
            "no_subscription"
        );
        let bedrock =
            dict(r#"{"loggedIn": true, "authMethod": "third_party", "apiProvider": "bedrock"}"#);
        assert_eq!(
            evaluate(&environment(&[]), &[], Ok(&bedrock), None).reason,
            "third_party"
        );
    }

    /// A stand-in `claude` that runs `body` as a shell script.
    fn fake_claude(name: &str, body: &str) -> Vec<String> {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("rr581-{}-{name}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("claude");
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        vec![path.to_string_lossy().into_owned()]
    }

    fn query(prefix: &[String], timeout: Duration) -> Result<Dict, String> {
        let environment: BTreeMap<OsString, OsString> = std::env::vars_os().collect();
        auth_status(prefix, &environment, "/", timeout)
    }

    #[test]
    fn a_slow_status_is_waited_for_and_a_stalled_one_is_stopped() {
        let slow = fake_claude("slow", &format!("sleep 1\necho '{SUBSCRIBED}'"));
        let status = query(&slow, Duration::from_secs(10)).unwrap();
        assert!(evaluate(&environment(&[]), &[], Ok(&status), None).ready());
        let started = Instant::now();
        let failure = query(&slow, Duration::from_millis(200)).unwrap_err();
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(
            failure,
            "`claude auth status` didn't answer within 0.2 seconds"
        );
    }

    #[test]
    fn a_garbled_or_missing_status_says_the_check_failed_not_to_sign_in() {
        let garbled = fake_claude("garbled", "echo 'Loading...'\nexit 1");
        let failure = query(&garbled, Duration::from_secs(10)).unwrap_err();
        assert_eq!(
            failure,
            "`claude auth status` exited with status 1 without a JSON status"
        );
        let readiness = evaluate(&environment(&[]), &[], Err(&failure), None);
        assert_eq!(
            (readiness.state, readiness.reason),
            ("unverified", "status_check_failed")
        );
        assert!(readiness.message.contains(&failure));
        assert!(!readiness.message.contains("claude auth login"));
        assert!(!readiness.ready());
        let missing = vec!["/nonexistent/rr581/claude".to_string()];
        assert!(
            query(&missing, Duration::from_secs(1))
                .unwrap_err()
                .starts_with("`claude auth status` couldn't start")
        );
    }

    #[test]
    fn a_timeout_followed_by_success_is_verified() {
        let mut answers = vec![
            Err("`claude auth status` didn't answer within 30 seconds".to_string()),
            Ok(dict(SUBSCRIBED)),
        ]
        .into_iter();
        let mut pauses = Vec::new();
        let status =
            auth_status_with_retries(|| answers.next().unwrap(), |pause| pauses.push(pause))
                .unwrap();
        assert_eq!(pauses, [Duration::from_secs(1)]);
        assert!(evaluate(&environment(&[]), &[], Ok(&status), None).ready());
    }

    #[test]
    fn retries_stop_after_three_failures_and_never_on_an_answer() {
        let mut calls = 0;
        let mut pauses = Vec::new();
        let failure = auth_status_with_retries(
            || {
                calls += 1;
                Err(format!("failure {calls}"))
            },
            |pause| pauses.push(pause),
        )
        .unwrap_err();
        assert_eq!(failure, "failure 3 (tried 3 times)");
        assert_eq!(pauses, STATUS_RETRY_BACKOFF);

        let mut calls = 0;
        let signed_out = auth_status_with_retries(
            || {
                calls += 1;
                Ok(dict(r#"{"loggedIn": false}"#))
            },
            |_| panic!("an answer is not retried"),
        )
        .unwrap();
        assert_eq!(calls, 1);
        let readiness = evaluate(&environment(&[]), &[], Ok(&signed_out), None);
        assert_eq!(readiness.reason, "not_logged_in");
        assert!(readiness.message.contains("claude auth login"));
        let metered = evaluate(
            &environment(&[("ANTHROPIC_API_KEY", "x")]),
            &[],
            Err("`claude auth status` didn't answer within 30 seconds"),
            None,
        );
        assert_eq!(
            (metered.state, metered.reason),
            ("blocked", "metered_environment")
        );
    }
}
