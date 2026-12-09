//! The projects window's list: git repositories in the projects folder plus folders opened from
//! elsewhere, and cloning, creating, publishing and the GitHub CLI's sign-in. The Mac app's
//! `Projects.swift` and `GitHubSetup.swift`.

use crate::shell::{self, Output};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// How long a quick question to GitHub may take.
pub const GH_TIMEOUT: Duration = Duration::from_secs(30);
/// How long a remote may take to say which branches it has.
pub const REMOTE_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Project {
    pub path: String,
    pub name: String,
    pub is_repository: bool,
    pub is_external: bool,
    pub branch: Option<String>,
    pub remote: Option<String>,
    /// "owner/name" on GitHub, lowercased, for the privacy lock.
    pub slug: Option<String>,
    pub web_url: Option<String>,
    pub changes: u32,
    pub ahead: u32,
    pub behind: u32,
    pub has_commits: bool,
    /// Seconds since 1970 of the last commit.
    pub last_commit: Option<f64>,
    /// Seconds since 1970 it was last opened here.
    pub last_opened: Option<f64>,
    /// A window is open on it.
    pub is_open: bool,
}

impl Project {
    fn new(path: &Path, is_external: bool) -> Project {
        Project {
            path: path.to_string_lossy().into_owned(),
            name: path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
            is_repository: path.join(".git").exists(),
            is_external,
            has_commits: true,
            ..Default::default()
        }
    }

    /// Fills in branch, change count and ahead/behind from `git status --porcelain=v2 --branch`.
    pub fn read_status(&mut self, status: &str) {
        self.branch = None;
        self.changes = 0;
        self.ahead = 0;
        self.behind = 0;
        self.has_commits = true;
        for line in status.lines() {
            if line == "# branch.oid (initial)" {
                self.has_commits = false;
            } else if let Some(head) = line.strip_prefix("# branch.head ") {
                self.branch = Some(if head == "(detached)" { "detached".into() } else { head.into() });
            } else if let Some(ab) = line.strip_prefix("# branch.ab ") {
                for part in ab.split(' ') {
                    if let Some(n) = part.strip_prefix('+') {
                        self.ahead = n.parse().unwrap_or(0);
                    }
                    if let Some(n) = part.strip_prefix('-') {
                        self.behind = n.parse().unwrap_or(0);
                    }
                }
            } else if !line.starts_with('#') && !line.is_empty() {
                self.changes += 1;
            }
        }
    }

    /// Reads a repository's state with git.
    pub fn inspect(&mut self) {
        if !self.is_repository {
            return;
        }
        let dir = PathBuf::from(&self.path);
        let status = shell::run("git", &["status", "--porcelain=v2", "--branch"], Some(&dir), false, Some(GH_TIMEOUT));
        if status.status != 0 {
            return;
        }
        self.read_status(&status.output);
        self.remote = remote_in(&shell::run("git", &["remote", "-v"], Some(&dir), false, Some(GH_TIMEOUT)).output);
        self.web_url = self.remote.as_deref().and_then(web_url);
        self.slug = self.web_url.as_deref().and_then(slug);
        let log = shell::run("git", &["log", "-1", "--format=%ct"], Some(&dir), false, Some(GH_TIMEOUT));
        if log.status == 0 {
            self.last_commit = log.output.trim().parse().ok();
        }
    }
}

/// The remote named origin, or the first one, from `git remote -v`.
pub fn remote_in(output: &str) -> Option<String> {
    let lines: Vec<Vec<&str>> = output.lines().map(|l| l.split(['\t', ' ']).filter(|s| !s.is_empty()).collect()).collect();
    let pick = lines.iter().find(|l| l.first() == Some(&"origin")).or(lines.first())?;
    pick.get(1).map(|s| s.to_string())
}

/// The remote as a page a browser can open.
pub fn web_url(remote: &str) -> Option<String> {
    let mut s = remote.trim().to_string();
    if s.is_empty() {
        return None;
    }
    if let Some(stripped) = s.strip_suffix(".git") {
        s = stripped.to_string();
    }
    if let Some(rest) = s.strip_prefix("git@") {
        let (host, path) = rest.split_once(':')?;
        s = format!("https://{host}/{path}");
    } else if let Some(rest) = s.strip_prefix("ssh://") {
        s = format!("https://{rest}");
    }
    let rest = s.split_once("://")?.1;
    let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
    let host = authority.rsplit('@').next()?.split(':').next()?;
    if host.is_empty() {
        return None;
    }
    Some(format!("https://{host}/{path}"))
}

/// "owner/name", lowercased, from a web URL.
pub fn slug(web_url: &str) -> Option<String> {
    let parts: Vec<&str> = web_url.split("://").nth(1)?.split('/').skip(1).filter(|p| !p.is_empty()).collect();
    if parts.len() < 2 {
        return None;
    }
    Some(parts[parts.len() - 2..].join("/").to_lowercase())
}

/// Every git repository in `folder`, plus the other folders opened before, each read with git.
pub fn list(folder: &Path, others: &[String]) -> Vec<Project> {
    let mut projects: Vec<Project> = std::fs::read_dir(folder)
        .map(|entries| {
            entries
                .flatten()
                .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
                .map(|e| Project::new(&e.path(), false))
                .filter(|p| p.is_repository)
                .collect()
        })
        .unwrap_or_default();
    for other in others {
        let path = Path::new(other);
        if path.is_dir() && !projects.iter().any(|p| crate::drafts::path_key(&p.path) == crate::drafts::path_key(other)) {
            projects.push(Project::new(path, true));
        }
    }
    // Side by side, a few at a time: each costs three git runs.
    let chunks = projects.len().div_ceil(8).max(1);
    std::thread::scope(|scope| {
        for group in projects.chunks_mut(chunks) {
            scope.spawn(move || group.iter_mut().for_each(Project::inspect));
        }
    });
    projects
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteRepo {
    pub name_with_owner: String,
    pub is_private: bool,
}

/// Your repositories on GitHub, through the GitHub CLI's sign-in.
pub fn github_repos() -> Result<Vec<RemoteRepo>, String> {
    let result = shell::run(
        "gh",
        &["repo", "list", "--limit", "300", "--json", "nameWithOwner,isPrivate"],
        None,
        false,
        Some(GH_TIMEOUT),
    );
    if result.status != 0 {
        return Err(explain(&result, "gh"));
    }
    Ok(serde_json::from_str(&result.output).unwrap_or_default())
}

/// Which of `slugs` are private: your own repositories in one call, others one at a time.
pub fn private_flags(slugs: &[String]) -> HashMap<String, bool> {
    let mut map: HashMap<String, bool> = github_repos()
        .unwrap_or_default()
        .into_iter()
        .map(|r| (r.name_with_owner.to_lowercase(), r.is_private))
        .collect();
    let others: Vec<&String> = slugs.iter().filter(|s| !map.contains_key(*s)).collect();
    let answers: Vec<(String, bool)> = std::thread::scope(|scope| {
        let handles: Vec<_> = others
            .iter()
            .map(|slug| {
                scope.spawn(move || {
                    let r = shell::run("gh", &["repo", "view", slug, "--json", "isPrivate", "--jq", ".isPrivate"], None, false, Some(GH_TIMEOUT));
                    (r.status == 0).then(|| (slug.to_string(), r.output.trim() == "true"))
                })
            })
            .collect();
        handles.into_iter().filter_map(|h| h.join().ok().flatten()).collect()
    });
    map.extend(answers);
    map.retain(|k, _| slugs.contains(k));
    map
}

/// The remote-tracking branches `git remote prune --dry-run` would remove, gone from the remote.
pub fn gone_branches(output: &str) -> Vec<String> {
    output.lines().filter_map(|l| l.split_once("[would prune] ").map(|(_, b)| b.trim().to_string())).collect()
}

/// What moving a project to the Recycle Bin would lose, spelled out for the question.
pub fn trash_warnings(path: &Path) -> Vec<String> {
    let mut project = Project::new(path, false);
    project.inspect();
    let mut risks = Vec::new();
    if !project.is_repository {
        risks.push("This folder isn't a git repository, so the Recycle Bin will hold the only copy.".to_string());
    } else if project.remote.is_none() {
        risks.push("It isn't on GitHub, so the Recycle Bin will hold the only copy.".to_string());
    } else {
        if project.changes > 0 {
            risks.push(plural(project.changes, "It has 1 uncommitted change.", "It has {} uncommitted changes."));
        }
        let listed = shell::run("git", &["remote"], Some(path), false, Some(GH_TIMEOUT));
        let remotes: Vec<String> = if listed.status == 0 { listed.output.lines().map(String::from).collect() } else { vec![] };
        let mut gone = Vec::new();
        let mut unchecked = false;
        for remote in &remotes {
            let pruned = shell::run("git", &["remote", "prune", "--dry-run", remote], Some(path), false, Some(REMOTE_TIMEOUT));
            if pruned.status == 0 {
                gone.extend(gone_branches(&pruned.output));
            } else {
                unchecked = true;
            }
        }
        let mut args: Vec<String> = vec!["rev-list".into(), "--count".into()];
        if project.has_commits {
            args.push("HEAD".into());
        }
        args.push("--branches".into());
        args.push("--not".into());
        args.extend(gone.iter().map(|g| format!("--exclude={g}")));
        args.push("--remotes".into());
        let refs: Vec<&str> = args.iter().map(String::as_str).collect();
        let count = shell::run("git", &refs, Some(path), false, Some(GH_TIMEOUT));
        let stashes = shell::run("git", &["stash", "list"], Some(path), false, Some(GH_TIMEOUT));
        let unpushed: Option<u32> = (count.status == 0).then(|| count.output.trim().parse().ok()).flatten();
        if let Some(n) = unpushed.filter(|n| *n > 0) {
            risks.push(plural(
                n,
                "It has 1 commit that isn't on GitHub, on one of its branches.",
                "It has {} commits that aren't on GitHub, across its branches.",
            ));
        }
        let stash_count = stashes.output.lines().count() as u32;
        if stashes.status == 0 && stash_count > 0 {
            risks.push(plural(stash_count, "It has 1 stash.", "It has {} stashes."));
        }
        if unpushed.is_none() || stashes.status != 0 {
            risks.push("Git couldn't count its commits that aren't on GitHub or its stashes, so it may hold work that's nowhere else.".into());
        } else if unchecked {
            risks.push("GitHub couldn't be reached, so commits on a branch deleted there since this PC last fetched aren't counted.".into());
        }
    }
    risks.push(if project.remote.is_some() {
        "The folder moves to the Recycle Bin, where you can restore it. The repository on GitHub isn't touched.".into()
    } else {
        "The folder moves to the Recycle Bin, where you can restore it.".into()
    });
    risks
}

fn plural(n: u32, one: &str, many: &str) -> String {
    if n == 1 { one.to_string() } else { many.replace("{}", &n.to_string()) }
}

/// The folder name a clone of `source` gets ("owner/name", or any git URL).
pub fn clone_name(source: &str) -> String {
    let s = source.trim().trim_end_matches('/');
    let mut name = s.rsplit(['/', '\\']).next().unwrap_or(s).to_string();
    if let Some(i) = name.rfind(':') {
        name = name[i + 1..].to_string();
    }
    if let Some(stripped) = name.strip_suffix(".git") {
        name = stripped.to_string();
    }
    name
}

/// Clones into the projects folder and returns the new folder.
pub fn clone(folder: &Path, source: &str, name: &str) -> Result<String, String> {
    let source = source.trim();
    let name = if name.trim().is_empty() { clone_name(source) } else { name.trim().to_string() };
    if source.is_empty() || name.is_empty() {
        return Err("Enter a repository URL or owner/name.".into());
    }
    let path = folder.join(&name);
    if path.exists() {
        return Err(format!("There's already something named “{name}” in {}.", folder.display()));
    }
    let _ = std::fs::create_dir_all(folder);
    let target = path.to_string_lossy().into_owned();
    let is_url = source.contains("://") || source.starts_with("git@");
    let result = if is_url {
        shell::run("git", &["clone", source, &target], None, true, Some(Duration::from_secs(1800)))
    } else {
        shell::run("gh", &["repo", "clone", source, &target], None, true, Some(Duration::from_secs(1800)))
    };
    if result.status != 0 {
        return Err(explain(&result, if is_url { "git" } else { "gh" }));
    }
    Ok(target)
}

/// A folder name made into one GitHub accepts.
pub fn github_name(name: &str) -> String {
    let mapped: String = name
        .trim()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || "._-".contains(c) { c } else { '-' })
        .collect();
    let mut single = String::new();
    for c in mapped.chars() {
        if !(c == '-' && single.ends_with('-')) {
            single.push(c);
        }
    }
    single.trim_start_matches('-').to_string()
}

/// Makes a new repository in the projects folder with a README and a first commit, and publishes
/// it to GitHub if asked ("private" or "public").
pub fn create(folder: &Path, name: &str, publish_as: Option<&str>) -> Result<String, String> {
    let name = name.trim();
    if name.is_empty() || name.contains(['/', '\\']) || name.starts_with('.') {
        return Err("A name can't be empty, start with a dot or contain a slash.".into());
    }
    let path = folder.join(name);
    if path.exists() {
        return Err(format!("There's already something named “{name}” in {}.", folder.display()));
    }
    std::fs::create_dir_all(&path).map_err(|e| e.to_string())?;
    let init = shell::run("git", &["init", "-b", "main"], Some(&path), true, Some(GH_TIMEOUT));
    if init.status != 0 {
        return Err(explain(&init, "git"));
    }
    let _ = std::fs::write(path.join("README.md"), format!("# {name}\n"));
    shell::run("git", &["add", "-A"], Some(&path), true, Some(GH_TIMEOUT));
    shell::run("git", &["commit", "-m", "Initial commit"], Some(&path), true, Some(GH_TIMEOUT));
    let target = path.to_string_lossy().into_owned();
    if let Some(visibility) = publish_as {
        publish(&path, visibility == "private").map_err(|e| format!("“{name}” was created on this PC. {e}"))?;
    }
    Ok(target)
}

/// Makes a GitHub repository for a local one, sets it as origin and pushes.
pub fn publish(path: &Path, private: bool) -> Result<String, String> {
    let mut project = Project::new(path, false);
    project.inspect();
    if project.remote.is_some() {
        return Err("This repository already has a remote.".into());
    }
    let name = github_name(&project.name);
    if name.is_empty() {
        return Err("The repository needs a name on GitHub.".into());
    }
    let taken = shell::run("gh", &["repo", "view", &name, "--json", "url", "--jq", ".url"], None, false, Some(GH_TIMEOUT));
    if taken.status == 0 && !taken.output.trim().is_empty() {
        return Err(format!("You already have a repository named “{name}” on GitHub. Choose another name."));
    }
    let source = path.to_string_lossy().into_owned();
    let mut args = vec!["repo", "create", &name, if private { "--private" } else { "--public" }, "--source", &source, "--remote", "origin"];
    if project.has_commits {
        args.push("--push");
    }
    let result = shell::run("gh", &args, Some(path), true, Some(Duration::from_secs(600)));
    if result.status != 0 {
        return Err(explain(&result, "gh"));
    }
    project.inspect();
    Ok(project.web_url.unwrap_or_default())
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum GitHubState {
    Ready,
    NotInstalled,
    SignedOut,
    Unknown,
}

/// Whether the GitHub CLI is installed and signed in.
pub fn github_state() -> GitHubState {
    let result = shell::run("gh", &["auth", "status", "--hostname", "github.com"], None, true, Some(GH_TIMEOUT));
    match result.status {
        0 => GitHubState::Ready,
        _ if is_missing_tool(&result) => GitHubState::NotInstalled,
        shell::TIMED_OUT => GitHubState::Unknown,
        _ => GitHubState::SignedOut,
    }
}

/// The command that installs the GitHub CLI: winget on Windows, Homebrew elsewhere.
pub fn gh_install_command() -> String {
    if cfg!(windows) {
        "winget install --id GitHub.cli -e --accept-source-agreements --accept-package-agreements".into()
    } else {
        "brew install gh".into()
    }
}

/// The one-time code in a line gh prints during a web sign-in ("XXXX-XXXX").
pub fn device_code(line: &str) -> Option<String> {
    line.split(|c: char| !(c.is_ascii_alphanumeric() || c == '-')).find_map(|word| {
        let (a, b) = word.split_once('-')?;
        let ok = |s: &str| s.len() == 4 && s.chars().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit());
        (ok(a) && ok(b)).then(|| word.to_string())
    })
}

pub fn is_missing_tool(result: &Output) -> bool {
    result.status == -1 || result.status == 127 || result.output.contains("is not recognized as")
}

/// What a failed git or gh command said, and what to do next when that's clear from it.
pub fn explain(result: &Output, tool: &str) -> String {
    if is_missing_tool(result) {
        return if tool == "gh" {
            format!("The GitHub CLI isn't installed. Install it ({}), then run: gh auth login", gh_install_command())
        } else {
            "git isn't installed. Install it: winget install --id Git.Git -e".into()
        };
    }
    let text = result.output.trim();
    let said = if text.is_empty() { format!("{tool} stopped without saying why.") } else { text.to_string() };
    match next_step(text, result.status) {
        Some(step) => format!("{said}\n\n{step}"),
        None => said,
    }
}

/// The way out of the failures git and gh commonly report.
pub fn next_step(output: &str, status: i32) -> Option<&'static str> {
    let t = output.to_lowercase();
    if t.contains("gh auth login") || t.contains("not logged in") || t.contains("bad credentials") || t.contains("authentication failed") {
        return Some("The GitHub CLI isn't signed in, or its sign-in has expired. Sign in from the line at the foot of the projects window, then try again.");
    }
    if status == shell::TIMED_OUT
        || t.contains("could not resolve host")
        || t.contains("error connecting to")
        || t.contains("network is unreachable")
        || t.contains("timed out")
    {
        return Some("GitHub couldn't be reached. Check the internet connection, then try again.");
    }
    if t.contains("name already exists") {
        return Some("You already have a repository with this name on GitHub. Choose another name, or rename that one on GitHub first.");
    }
    if t.contains("could not resolve to a repository") || t.contains("repository not found") {
        return Some("Check the owner and the name. A private repository shows only to an account that can see it: gh auth status says which account the GitHub CLI is using.");
    }
    if t.contains("permission denied (publickey)") {
        return Some("Git couldn't sign in to GitHub over SSH. Use the repository's HTTPS address instead, or add an SSH key to your GitHub account.");
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_porcelain_v2() {
        let mut p = Project::default();
        p.read_status("# branch.oid abc\n# branch.head main\n# branch.upstream origin/main\n# branch.ab +2 -3\n1 .M N... a\n? b\n");
        assert_eq!((p.branch.as_deref(), p.ahead, p.behind, p.changes, p.has_commits), (Some("main"), 2, 3, 2, true));
        p.read_status("# branch.oid (initial)\n# branch.head (detached)\n");
        assert_eq!((p.branch.as_deref(), p.has_commits), (Some("detached"), false));
    }

    #[test]
    fn remotes_and_urls() {
        let out = "upstream\thttps://github.com/a/b.git (fetch)\norigin\tgit@github.com:Me/App.git (fetch)\n";
        assert_eq!(remote_in(out).as_deref(), Some("git@github.com:Me/App.git"));
        assert_eq!(remote_in("").as_deref(), None);
        assert_eq!(web_url("git@github.com:Me/App.git").as_deref(), Some("https://github.com/Me/App"));
        assert_eq!(web_url("https://user:pw@github.com:443/a/b.git").as_deref(), Some("https://github.com/a/b"));
        assert_eq!(web_url("ssh://git@github.com/a/b").as_deref(), Some("https://github.com/a/b"));
        assert_eq!(slug("https://github.com/Me/App").as_deref(), Some("me/app"));
        assert_eq!(slug("https://github.com/Me").as_deref(), None);
    }

    #[test]
    fn names() {
        assert_eq!(clone_name("owner/name"), "name");
        assert_eq!(clone_name("https://github.com/o/n.git"), "n");
        assert_eq!(clone_name("git@github.com:o/n.git"), "n");
        assert_eq!(clone_name("git@host:n.git"), "n");
        assert_eq!(github_name("  -My  App!"), "My-App-");
        assert_eq!(gone_branches(" * [would prune] origin/old\n x\n"), vec!["origin/old"]);
    }

    #[test]
    fn finds_the_device_code() {
        assert_eq!(device_code("! First copy your one-time code: 1A2B-C3D4").as_deref(), Some("1A2B-C3D4"));
        assert_eq!(device_code("Press Enter to open github.com in your browser..."), None);
        assert_eq!(device_code("git-protocol https"), None);
    }

    #[test]
    fn explains_failures() {
        let missing = Output { status: -1, output: "gh: program not found".into() };
        assert!(explain(&missing, "gh").starts_with("The GitHub CLI isn't installed."));
        let auth = Output { status: 1, output: "To get started with GitHub CLI, please run:  gh auth login".into() };
        assert!(explain(&auth, "gh").contains("isn't signed in"));
        let empty = Output { status: 1, output: "".into() };
        assert_eq!(explain(&empty, "git"), "git stopped without saying why.");
    }

    #[test]
    fn creates_a_repository() {
        let dir = tempfile::tempdir().unwrap();
        assert!(create(dir.path(), ".x", None).is_err());
        let made = create(dir.path(), "app", None).unwrap();
        assert!(Path::new(&made).join(".git").exists());
        assert!(create(dir.path(), "app", None).unwrap_err().contains("already something named"));
        let listed = list(dir.path(), &[]);
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].branch.as_deref(), Some("main"));
        let warnings = trash_warnings(Path::new(&made));
        assert!(warnings[0].contains("isn't on GitHub"));
    }
}
