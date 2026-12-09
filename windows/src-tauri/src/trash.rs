//! Moving to the Recycle Bin and back, and what moving a file or folder from the sidebar would lose.

use crate::git::{GitState, GitStatus};
use std::path::Path;

pub fn move_to_bin(path: &Path) -> Result<(), String> {
    trash::delete(path).map_err(|e| e.to_string())
}

/// Puts back the item most recently moved to the Recycle Bin from `path`.
#[cfg(any(windows, all(unix, not(target_os = "macos"))))]
pub fn restore(path: &Path) -> Result<(), String> {
    use trash::os_limited;
    let wanted = crate::drafts::path_key(&path.to_string_lossy());
    let mut items: Vec<_> = os_limited::list()
        .map_err(|e| e.to_string())?
        .into_iter()
        .filter(|item| crate::drafts::path_key(&item.original_path().to_string_lossy()) == wanted)
        .collect();
    items.sort_by_key(|i| i.time_deleted);
    let newest = items.pop().ok_or("It's no longer in the Recycle Bin.")?;
    os_limited::restore_all([newest]).map_err(|e| e.to_string())
}

#[cfg(target_os = "macos")]
pub fn restore(_path: &Path) -> Result<(), String> {
    Err("Put it back from the Trash in Finder.".into())
}

/// What moving a file or folder in the sidebar to the Recycle Bin would lose that git doesn't
/// have. Empty when everything in it is committed. `relative` uses "/" and no trailing slash.
pub fn risks(relative: &str, is_dir: bool, status: Option<&GitStatus>) -> Vec<String> {
    let mut risks = Vec::new();
    let Some(status) = status else {
        risks.push("Git didn't answer in time, so it can't say whether all of it is committed.".into());
        return risks;
    };
    let state = state_of(status, relative, is_dir);
    if !status.is_repository {
        risks.push("This folder isn't a git repository, so the Recycle Bin will hold the only copy.".into());
    } else if matches!(state, Some(GitState::Untracked | GitState::Added)) {
        risks.push("It isn't committed, so the Recycle Bin will hold the only copy.".into());
    } else if state == Some(GitState::Ignored) {
        risks.push("Git ignores it, so the Recycle Bin will hold the only copy.".into());
    } else if is_dir {
        let prefix = format!("{relative}/");
        let inside: Vec<(&String, &GitState)> =
            status.entries.iter().filter(|(k, v)| k.starts_with(&prefix) && **v != GitState::Deleted).collect();
        let names = |paths: Vec<&String>| {
            let shown: Vec<&str> = paths.iter().take(3).map(|p| &p[prefix.len()..]).collect();
            shown.join(", ") + if paths.len() > 3 { ", …" } else { "" }
        };
        let new: Vec<&String> = inside.iter().filter(|(_, v)| matches!(v, GitState::Untracked | GitState::Added)).map(|(k, _)| *k).collect();
        if !new.is_empty() {
            risks.push(format!("Some of what's in it isn't committed ({}), so the Recycle Bin will hold the only copy of that.", names(new)));
        }
        let changed = inside.iter().filter(|(_, v)| matches!(v, GitState::Modified | GitState::Renamed | GitState::Conflicted)).count();
        if changed == 1 {
            risks.push("1 file in it has changes that aren't committed.".into());
        } else if changed > 1 {
            risks.push(format!("{changed} files in it have changes that aren't committed."));
        }
        let ignored: Vec<&String> = inside.iter().filter(|(_, v)| **v == GitState::Ignored).map(|(k, _)| *k).collect();
        if !ignored.is_empty() {
            risks.push(format!("Git ignores some of what's in it ({}), so the Recycle Bin will hold the only copy of that.", names(ignored)));
        }
    } else if state.is_some_and(|s| s != GitState::Deleted) {
        risks.push("It has changes that aren't committed.".into());
    }
    risks
}

/// The state of a file or folder at `path`, looking up through untracked and ignored folders.
pub fn state_of(status: &GitStatus, path: &str, is_dir: bool) -> Option<GitState> {
    let own = if is_dir { status.entries.get(&format!("{path}/")) } else { None };
    if let Some(s) = own.or_else(|| status.entries.get(path)) {
        return Some(*s);
    }
    if let Some(s) = status.enclosing_state {
        return Some(s);
    }
    let parts: Vec<&str> = path.split('/').collect();
    let mut prefix = String::new();
    for part in &parts[..parts.len().saturating_sub(1)] {
        prefix.push_str(part);
        prefix.push('/');
        if let Some(s) = status.entries.get(&prefix) {
            if matches!(s, GitState::Untracked | GitState::Ignored) {
                return Some(*s);
            }
        }
    }
    if is_dir && status.changed_directories.contains(path) {
        return Some(GitState::Modified);
    }
    None
}

/// For the sidebar: the risks of moving `path` (inside `root`) to the Recycle Bin.
pub fn warnings(path: &Path) -> Vec<String> {
    let Some(parent) = path.parent() else { return vec![] };
    let status = crate::git::status(parent, Some(std::time::Duration::from_secs(10)));
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    risks(&name, path.is_dir(), status.as_ref())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sidebar_risks() {
        let status = GitStatus::parse("## main\0?? new.txt\0 M src/a.rs\0?? src/b.rs\0!! src/gen/\0 M clean/x\0");
        assert!(risks("committed.txt", false, Some(&status)).is_empty());
        assert_eq!(risks("new.txt", false, Some(&status)), vec!["It isn't committed, so the Recycle Bin will hold the only copy."]);
        let folder = risks("src", true, Some(&status));
        assert_eq!(folder.len(), 3);
        assert!(folder[0].contains("(b.rs)"));
        assert_eq!(folder[1], "1 file in it has changes that aren't committed.");
        assert!(folder[2].contains("(gen/)"));
        assert_eq!(state_of(&status, "src/gen/x.o", false), Some(GitState::Ignored));
        assert_eq!(state_of(&status, "clean", true), Some(GitState::Modified));
        assert!(risks("x", false, None)[0].contains("didn't answer"));
        assert!(risks("x", false, Some(&GitStatus::default()))[0].contains("isn't a git repository"));
    }
}
