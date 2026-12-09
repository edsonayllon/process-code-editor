//! What `git status` says about a working tree, and the files git knows. The Mac app's `Git.swift`.

use crate::shell;
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum GitState {
    Modified,
    Added,
    Untracked,
    Deleted,
    Renamed,
    Conflicted,
    Ignored,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GitStatus {
    pub is_repository: bool,
    pub branch: Option<String>,
    pub ahead: u32,
    pub behind: u32,
    /// State by path relative to the opened folder, with "/" separators. Directories end in "/".
    pub entries: BTreeMap<String, GitState>,
    /// Directories that hold a change somewhere below them (no trailing slash).
    pub changed_directories: BTreeSet<String>,
    /// The state of everything here when the opened folder lies inside an untracked or ignored
    /// folder of the repository.
    pub enclosing_state: Option<GitState>,
}

impl GitStatus {
    /// Parses `git status --porcelain=v1 -z --branch`.
    pub fn parse(output: &str) -> GitStatus {
        let mut status = GitStatus { is_repository: true, ..Default::default() };
        let mut fields = output.split('\0').filter(|f| !f.is_empty());
        while let Some(field) = fields.next() {
            let chars: Vec<char> = field.chars().take(3).collect();
            if chars.len() < 3 {
                continue;
            }
            let (x, y) = (chars[0], chars[1]);
            let path: String = field.chars().skip(3).collect();
            if x == '#' && y == '#' {
                status.parse_branch(&path);
                continue;
            }
            let state = if x == '?' {
                GitState::Untracked
            } else if x == '!' {
                GitState::Ignored
            } else if x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D') {
                GitState::Conflicted
            } else if x == 'D' || y == 'D' {
                GitState::Deleted
            } else if x == 'R' || y == 'R' || x == 'C' || y == 'C' {
                fields.next(); // the path it was renamed from
                GitState::Renamed
            } else if x == 'A' {
                GitState::Added
            } else {
                GitState::Modified
            };
            status.entries.insert(path.clone(), state);
            if state == GitState::Ignored {
                continue;
            }
            let mut dir = path.trim_end_matches('/').to_string();
            while let Some(slash) = dir.rfind('/') {
                dir.truncate(slash);
                if dir.is_empty() || !status.changed_directories.insert(dir.clone()) {
                    break;
                }
            }
        }
        status
    }

    fn parse_branch(&mut self, line: &str) {
        // "main...origin/main [ahead 1, behind 2]", "No commits yet on main", "HEAD (no branch)"
        let mut text = line.to_string();
        if let Some(i) = text.find(" [") {
            let counts = text[i + 2..].trim_end_matches(']').to_string();
            for part in counts.split(',') {
                let words: Vec<&str> = part.split_whitespace().collect();
                if words.len() == 2 {
                    if let Ok(n) = words[1].parse() {
                        match words[0] {
                            "ahead" => self.ahead = n,
                            "behind" => self.behind = n,
                            _ => {}
                        }
                    }
                }
            }
            text.truncate(i);
        }
        if let Some(rest) = text.strip_prefix("No commits yet on ") {
            text = rest.to_string();
        }
        if let Some(i) = text.find("...") {
            text.truncate(i);
        }
        self.branch = Some(if text.starts_with("HEAD (no branch)") { "detached".into() } else { text });
    }

    /// Rebases the paths onto a subfolder of the repository (`prefix` ends in "/").
    pub fn relative_to(&self, prefix: &str) -> GitStatus {
        let mut copy = GitStatus {
            is_repository: self.is_repository,
            branch: self.branch.clone(),
            ahead: self.ahead,
            behind: self.behind,
            ..Default::default()
        };
        for (path, state) in &self.entries {
            if path.starts_with(prefix) && path.len() > prefix.len() {
                copy.entries.insert(path[prefix.len()..].to_string(), *state);
            } else if path.ends_with('/')
                && prefix.starts_with(path.as_str())
                && matches!(state, GitState::Untracked | GitState::Ignored)
            {
                copy.enclosing_state = Some(*state);
            }
        }
        for dir in &self.changed_directories {
            if let Some(rest) = dir.strip_prefix(prefix) {
                copy.changed_directories.insert(rest.to_string());
            }
        }
        copy
    }
}

/// The status of the repository holding `root`; None if git didn't answer within `timeout`.
pub fn status(root: &Path, timeout: Option<Duration>) -> Option<GitStatus> {
    let deadline = timeout.map(|t| Instant::now() + t);
    let result = shell::run(
        "git",
        &["--no-optional-locks", "status", "--porcelain=v1", "-z", "--branch", "--ignored=matching"],
        Some(root),
        false,
        timeout,
    );
    if result.status == shell::TIMED_OUT {
        return None;
    }
    if result.status != 0 {
        return Some(GitStatus::default());
    }
    let mut status = GitStatus::parse(&result.output);
    let left = deadline.map(|d| d.saturating_duration_since(Instant::now()));
    if left == Some(Duration::ZERO) {
        return None;
    }
    let top = shell::run("git", &["rev-parse", "--show-prefix"], Some(root), false, left);
    if top.status == shell::TIMED_OUT {
        return None;
    }
    let prefix = top.output.trim();
    if !prefix.is_empty() {
        status = status.relative_to(prefix);
    }
    Some(status)
}

/// Every file git knows about or would add, relative to `root`; None outside a repository.
pub fn files(root: &Path) -> Option<Vec<String>> {
    let result = shell::run(
        "git",
        &["ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        Some(root),
        false,
        Some(Duration::from_secs(20)),
    );
    if result.status != 0 {
        return None;
    }
    Some(result.output.split('\0').filter(|s| !s.is_empty()).map(String::from).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_branch_and_states() {
        let out = "## main...origin/main [ahead 2, behind 1]\0 M Sources/a.swift\0?? new/\0R  b.txt\0old.txt\0UU c\0!! build/\0A  d\0 D e\0";
        let s = GitStatus::parse(out);
        assert_eq!(s.branch.as_deref(), Some("main"));
        assert_eq!((s.ahead, s.behind), (2, 1));
        assert_eq!(s.entries["Sources/a.swift"], GitState::Modified);
        assert_eq!(s.entries["new/"], GitState::Untracked);
        assert_eq!(s.entries["b.txt"], GitState::Renamed);
        assert!(!s.entries.contains_key("old.txt"));
        assert_eq!(s.entries["c"], GitState::Conflicted);
        assert_eq!(s.entries["build/"], GitState::Ignored);
        assert_eq!(s.entries["d"], GitState::Added);
        assert_eq!(s.entries["e"], GitState::Deleted);
        assert!(s.changed_directories.contains("Sources"));
        assert!(!s.changed_directories.contains("build"));
    }

    #[test]
    fn parses_unusual_branches() {
        assert_eq!(GitStatus::parse("## No commits yet on main\0").branch.as_deref(), Some("main"));
        assert_eq!(GitStatus::parse("## HEAD (no branch)\0").branch.as_deref(), Some("detached"));
    }

    #[test]
    fn rebases_onto_a_subfolder() {
        let s = GitStatus::parse("## main\0 M app/src/x.rs\0 M other.txt\0").relative_to("app/");
        assert_eq!(s.entries.keys().collect::<Vec<_>>(), vec!["src/x.rs"]);
        assert!(s.changed_directories.contains("src"));
        let inside = GitStatus::parse("## main\0?? scratch/\0").relative_to("scratch/deep/");
        assert_eq!(inside.enclosing_state, Some(GitState::Untracked));
    }
}
