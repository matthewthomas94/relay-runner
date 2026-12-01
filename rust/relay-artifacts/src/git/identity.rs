//! The identity a commit Relay makes in the user's repository carries
//! (RR-573). A base Mac has no `user.name` or `user.email`, and may set
//! `user.useConfigOnly`, so Git refuses to guess one and the commit fails.
//! Relay never writes the user's config; it passes `GIT_AUTHOR_*` and
//! `GIT_COMMITTER_*` to the commands that commit instead.

use std::collections::HashMap;
use std::path::Path;
use std::process::Stdio;

/// The name Relay commits under when Git has none.
pub const RELAY_NAME: &str = "Relay Runner";
/// The email Relay commits under when Git has none.
pub const RELAY_EMAIL: &str = "relay-runner@localhost";

/// `GIT_AUTHOR_*` and `GIT_COMMITTER_*` for a commit Relay makes in `repo`:
/// a worker merge, a ticket write, or a worker's own commits. Each value is
/// the one the user's Git would use (this process's environment, then
/// `repo`'s config), else Relay's.
pub fn identity_environment(repo: &Path) -> Vec<(String, String)> {
    identity_from(|name| std::env::var(name).ok(), &configured(repo))
}

/// [`identity_environment`] from an environment lookup and the identity
/// keys Git's config holds, lowercased as `git config` prints them.
pub fn identity_from(
    environment: impl Fn(&str) -> Option<String>,
    configured: &HashMap<String, String>,
) -> Vec<(String, String)> {
    let present = |value: Option<String>| value.filter(|value| !value.trim().is_empty());
    let mut identity = Vec::with_capacity(4);
    for role in ["author", "committer"] {
        for (field, fallback) in [("name", RELAY_NAME), ("email", RELAY_EMAIL)] {
            let variable = format!("GIT_{}_{}", role.to_uppercase(), field.to_uppercase());
            // Git's own order: the variable, `<role>.<field>`, `user.<field>`,
            // and for an email `$EMAIL`.
            let value = present(environment(&variable))
                .or_else(|| present(configured.get(&format!("{role}.{field}")).cloned()))
                .or_else(|| present(configured.get(&format!("user.{field}")).cloned()))
                .or_else(|| present((field == "email").then(|| environment("EMAIL")).flatten()))
                .unwrap_or_else(|| fallback.to_string());
            identity.push((variable, value));
        }
    }
    identity
}

/// The identity keys `repo`'s config holds, every scope included; the last
/// value of a key wins, as `git config --get` reads it. Empty when Git
/// cannot run or there are none.
fn configured(repo: &Path) -> HashMap<String, String> {
    let Ok(mut command) = super::command() else {
        return HashMap::new();
    };
    let Ok(output) = command
        .arg("-C")
        .arg(repo)
        .args([
            "config",
            "-z",
            "--get-regexp",
            r"^(user|author|committer)\.(name|email)$",
        ])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return HashMap::new();
    };
    parse_config(&String::from_utf8_lossy(&output.stdout))
}

/// `git config -z --get-regexp` output: `key\nvalue` entries, each ended
/// by NUL.
fn parse_config(text: &str) -> HashMap<String, String> {
    text.split('\0')
        .filter_map(|entry| {
            let (key, value) = entry.split_once('\n')?;
            Some((key.to_string(), value.to_string()))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lookup(pairs: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let pairs: HashMap<String, String> = pairs
            .iter()
            .map(|(key, value)| (key.to_string(), value.to_string()))
            .collect();
        move |name| pairs.get(name).cloned()
    }

    fn relay() -> Vec<(String, String)> {
        [
            ("GIT_AUTHOR_NAME", RELAY_NAME),
            ("GIT_AUTHOR_EMAIL", RELAY_EMAIL),
            ("GIT_COMMITTER_NAME", RELAY_NAME),
            ("GIT_COMMITTER_EMAIL", RELAY_EMAIL),
        ]
        .map(|(key, value)| (key.to_string(), value.to_string()))
        .to_vec()
    }

    #[test]
    fn no_identity_anywhere_is_relays() {
        assert_eq!(identity_from(lookup(&[]), &HashMap::new()), relay());
    }

    #[test]
    fn blank_values_count_as_missing() {
        let configured = parse_config("user.name\n \0user.email\n\0");
        assert_eq!(
            identity_from(lookup(&[("GIT_AUTHOR_NAME", "")]), &configured),
            relay()
        );
    }

    #[test]
    fn the_users_config_wins_over_relays() {
        let configured = parse_config("user.name\nAda Lovelace\0user.email\nada@example.com\0");
        let identity = identity_from(lookup(&[]), &configured);
        assert_eq!(
            identity,
            [
                ("GIT_AUTHOR_NAME", "Ada Lovelace"),
                ("GIT_AUTHOR_EMAIL", "ada@example.com"),
                ("GIT_COMMITTER_NAME", "Ada Lovelace"),
                ("GIT_COMMITTER_EMAIL", "ada@example.com"),
            ]
            .map(|(key, value)| (key.to_string(), value.to_string()))
            .to_vec()
        );
    }

    #[test]
    fn git_precedence_holds_per_field() {
        // The variable beats the role key, which beats `user.*`; `$EMAIL`
        // fills only an email; a missing field alone falls back to Relay.
        let configured =
            parse_config("user.name\nUser\0committer.name\nCommitter\0user.name\nLast User\0");
        let environment = lookup(&[
            ("GIT_AUTHOR_NAME", "Variable"),
            ("EMAIL", "mail@example.com"),
        ]);
        assert_eq!(
            identity_from(environment, &configured),
            [
                ("GIT_AUTHOR_NAME", "Variable"),
                ("GIT_AUTHOR_EMAIL", "mail@example.com"),
                ("GIT_COMMITTER_NAME", "Committer"),
                ("GIT_COMMITTER_EMAIL", "mail@example.com"),
            ]
            .map(|(key, value)| (key.to_string(), value.to_string()))
            .to_vec()
        );
        assert_eq!(
            configured.get("user.name").map(String::as_str),
            Some("Last User")
        );
    }

    #[test]
    fn a_partial_config_falls_back_only_where_missing() {
        let configured = parse_config("user.email\nada@example.com\0");
        let identity = identity_from(lookup(&[]), &configured);
        assert_eq!(identity[0].1, RELAY_NAME);
        assert_eq!(identity[1].1, "ada@example.com");
    }
}
