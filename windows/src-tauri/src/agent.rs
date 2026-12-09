//! The coding agents a terminal tab can start, the shell that runs them, and how each is started,
//! carried on and installed. The Mac app's `Agent` (Settings.swift) and the start-up half of
//! `TerminalSession.swift`.

use serde::{Deserialize, Serialize};
use std::path::Path;

/// The family of shell a terminal runs, which decides how commands are written for it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ShellKind {
    /// PowerShell 7 (`pwsh`) or Windows PowerShell (`powershell`).
    PowerShell,
    /// Command Prompt.
    Cmd,
    /// bash, zsh, sh: Git Bash or WSL's bash on Windows, the user's shell elsewhere.
    Posix,
}

impl ShellKind {
    pub fn of(program: &str) -> ShellKind {
        match stem(program).to_lowercase().as_str() {
            "pwsh" | "powershell" => ShellKind::PowerShell,
            "cmd" => ShellKind::Cmd,
            _ => ShellKind::Posix,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Agent {
    pub id: String,
    pub name: String,
    pub command: String,
    /// The command that carries on the folder's last conversation. Only Claude Code keeps its
    /// conversations where they can be found by folder.
    pub resume_command: Option<String>,
}

impl Agent {
    pub fn presets() -> Vec<Agent> {
        vec![
            Agent {
                id: "claude".into(),
                name: "Claude Code".into(),
                command: "claude".into(),
                resume_command: Some("claude --continue".into()),
            },
            Agent { id: "codex".into(), name: "Codex".into(), command: "codex".into(), resume_command: None },
            Agent { id: "gemini".into(), name: "Gemini".into(), command: "gemini".into(), resume_command: None },
        ]
    }

    pub fn custom(command: &str) -> Agent {
        Agent { id: "custom".into(), name: command.into(), command: command.into(), resume_command: None }
    }

    /// The program the command runs, its first word.
    pub fn program(&self) -> &str {
        self.command.split_whitespace().next().unwrap_or(&self.command)
    }

    /// What installs the agent when it isn't found, typed into its terminal so the install runs in
    /// sight, then starts it. Only the agents this knows; a custom command may not start with a
    /// program's name. Command Prompt gets none: the tab offers nothing there.
    pub fn install_command(&self, shell: ShellKind) -> Option<String> {
        match (self.id.as_str(), shell) {
            // Anthropic's native installer for Windows puts claude.exe in ~\.local\bin.
            ("claude", ShellKind::PowerShell) => Some(
                "irm https://claude.ai/install.ps1 | iex; $env:Path = \"$env:USERPROFILE\\.local\\bin;$env:Path\"; claude".into(),
            ),
            ("claude", ShellKind::Posix) => Some(
                "curl -fsSL https://claude.ai/install.sh | bash && export PATH=\"$HOME/.local/bin:$PATH\" && claude".into(),
            ),
            ("codex", s) => npm_install("Codex", "@openai/codex", "codex", s),
            ("gemini", s) => npm_install("Gemini", "@google/gemini-cli", "gemini", s),
            _ => None,
        }
    }
}

/// Codex and Gemini come from npm. Without Node, PowerShell installs it with winget first, then
/// reads the PATH again so npm is found in the same tab.
fn npm_install(name: &str, package: &str, then: &str, shell: ShellKind) -> Option<String> {
    match shell {
        ShellKind::PowerShell => Some(format!(
            "if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {{ winget install -e --id OpenJS.NodeJS.LTS --accept-source-agreements --accept-package-agreements; \
             $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User') }}; \
             if (Get-Command npm -ErrorAction SilentlyContinue) {{ npm install -g {package}; if ($?) {{ {then} }} }} \
             else {{ Write-Host '{name} installs with Node (https://nodejs.org). Install it, then open a new agent tab.' }}"
        )),
        ShellKind::Posix => Some(format!(
            "if command -v npm >/dev/null; then npm install -g {package}; \
             else echo \"{name} installs with Node (https://nodejs.org). Install it, then open a new agent tab.\"; false; fi && {then}"
        )),
        ShellKind::Cmd => None,
    }
}

/// How soon after starting a failed resume counts as finding nothing to carry on.
pub const RESUME_GRACE: u32 = 10;

/// What the agent's tab runs. A resume that exits 1 within a few seconds found nothing to carry
/// on (Claude Code says so and exits 1 at once), so the agent starts fresh instead. One that fails
/// later was a conversation that ended, and is not started again.
pub fn start_command(agent: &Agent, resume: bool, shell: ShellKind, grace: u32) -> String {
    let Some(resume_command) = agent.resume_command.as_ref().filter(|_| resume) else {
        return agent.command.clone();
    };
    match shell {
        ShellKind::PowerShell => format!(
            "$__pc_started = Get-Date; {resume_command}; if ($LASTEXITCODE -eq 1 -and ((Get-Date) - $__pc_started).TotalSeconds -lt {grace}) {{ {} }}",
            agent.command
        ),
        ShellKind::Posix => format!(
            "__pc_started=$(date +%s); {resume_command} || {{ [ $? -eq 1 ] && [ $(($(date +%s) - __pc_started)) -lt {grace} ] && {}; }}",
            agent.command
        ),
        // Command Prompt can't time the attempt; a failed resume starts fresh.
        ShellKind::Cmd => format!("{resume_command} || {}", agent.command),
    }
}

/// The arguments that start the shell: with an agent, the agent first and the shell's prompt once
/// it exits.
pub fn shell_arguments(shell_program: &str, agent: Option<&Agent>, resume: bool) -> Vec<String> {
    let kind = ShellKind::of(shell_program);
    let command = agent.map(|a| start_command(a, resume, kind, RESUME_GRACE));
    match (kind, command) {
        (ShellKind::PowerShell, None) => vec!["-NoLogo".into()],
        (ShellKind::PowerShell, Some(c)) => vec!["-NoLogo".into(), "-NoExit".into(), "-Command".into(), c],
        (ShellKind::Cmd, None) => vec![],
        (ShellKind::Cmd, Some(c)) => vec!["/K".into(), c],
        (ShellKind::Posix, None) => vec!["-l".into()],
        (ShellKind::Posix, Some(c)) => {
            vec!["-l".into(), "-i".into(), "-c".into(), format!("{c}; exec {} -l", posix_escaped(shell_program))]
        }
    }
}

/// The arguments that ask the shell, as its terminal would start, whether it finds `program`.
pub fn which_arguments(shell_program: &str, program: &str) -> Vec<String> {
    match ShellKind::of(shell_program) {
        ShellKind::PowerShell => vec![
            "-NoLogo".into(),
            "-Command".into(),
            format!("if (Get-Command '{}' -ErrorAction SilentlyContinue) {{ exit 0 }} else {{ exit 1 }}", program.replace('\'', "''")),
        ],
        ShellKind::Cmd => vec!["/C".into(), format!("where {program} >nul 2>&1")],
        ShellKind::Posix => vec![
            "-l".into(),
            "-i".into(),
            "-c".into(),
            format!("command -v -- {} >/dev/null 2>&1", posix_escaped(program)),
        ],
    }
}

/// The file name without its extension, splitting on either slash whatever system this is.
pub fn stem(path: &str) -> String {
    let name = path.rsplit(['/', '\\']).next().unwrap_or(path);
    match name.rfind('.') {
        Some(i) if i > 0 => name[..i].to_string(),
        _ => name.to_string(),
    }
}

pub fn posix_escaped(s: &str) -> String {
    if !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || "-_./=:@%+,".contains(c)) {
        return s.to_string();
    }
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Claude Code shortens a long folder name to its first 200 characters and adds its hash.
pub const CLAUDE_NAME_LIMIT: usize = 200;

/// Claude Code's hash of a path: Java's string hash over the UTF-16 units, 32 bits, without sign.
pub fn claude_hash(path: &str) -> i64 {
    let mut hash: i32 = 0;
    for unit in path.encode_utf16() {
        hash = (hash << 5).wrapping_sub(hash).wrapping_add(unit as i32);
    }
    (hash as i64).abs()
}

fn base36(mut n: i64) -> String {
    if n == 0 {
        return "0".into();
    }
    let digits = b"0123456789abcdefghijklmnopqrstuvwxyz";
    let mut out = Vec::new();
    while n > 0 {
        out.push(digits[(n % 36) as usize]);
        n /= 36;
    }
    out.reverse();
    String::from_utf8(out).unwrap()
}

/// The folder in ~/.claude/projects that holds the conversations for `path`: every UTF-16 unit
/// but an ASCII letter or digit made a dash (C:\Users\me\app → C--Users-me-app).
pub fn claude_folder_name(path: &str) -> String {
    let name: String = path
        .encode_utf16()
        .map(|u| if u < 128 && (u as u8).is_ascii_alphanumeric() { u as u8 as char } else { '-' })
        .collect();
    if name.chars().count() <= CLAUDE_NAME_LIMIT {
        return name;
    }
    let cut: String = name.chars().take(CLAUDE_NAME_LIMIT).collect();
    format!("{cut}-{}", base36(claude_hash(path)))
}

/// Whether Claude Code has an earlier conversation in `folder` to carry on.
pub fn has_conversation(agent: &Agent, folder: &Path, home: &Path) -> bool {
    if agent.id != "claude" || agent.resume_command.is_none() {
        return false;
    }
    let projects = home.join(".claude").join("projects");
    let mut spellings = vec![folder.to_string_lossy().into_owned()];
    if let Ok(real) = dunce::canonicalize(folder) {
        spellings.push(real.to_string_lossy().into_owned());
    }
    spellings.iter().any(|p| {
        std::fs::read_dir(projects.join(claude_folder_name(p)))
            .map(|entries| {
                entries.flatten().any(|e| {
                    let name = e.file_name().to_string_lossy().into_owned();
                    name.ends_with(".jsonl") && !name.starts_with("agent-")
                })
            })
            .unwrap_or(false)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn claude() -> Agent {
        Agent::presets().remove(0)
    }

    #[test]
    fn shell_kinds() {
        assert_eq!(ShellKind::of(r"C:\Program Files\PowerShell\7\pwsh.exe"), ShellKind::PowerShell);
        assert_eq!(ShellKind::of("powershell.exe"), ShellKind::PowerShell);
        assert_eq!(ShellKind::of(r"C:\Windows\System32\cmd.exe"), ShellKind::Cmd);
        assert_eq!(ShellKind::of(r"C:\Program Files\Git\bin\bash.exe"), ShellKind::Posix);
        assert_eq!(ShellKind::of("/bin/zsh"), ShellKind::Posix);
    }

    #[test]
    fn resume_falls_back_to_a_fresh_start() {
        assert_eq!(start_command(&claude(), false, ShellKind::PowerShell, 10), "claude");
        let ps = start_command(&claude(), true, ShellKind::PowerShell, 10);
        assert_eq!(
            ps,
            "$__pc_started = Get-Date; claude --continue; if ($LASTEXITCODE -eq 1 -and ((Get-Date) - $__pc_started).TotalSeconds -lt 10) { claude }"
        );
        let sh = start_command(&claude(), true, ShellKind::Posix, 10);
        assert!(sh.starts_with("__pc_started=$(date +%s); claude --continue || {"));
        assert_eq!(start_command(&claude(), true, ShellKind::Cmd, 10), "claude --continue || claude");
        // Agents with no resume start fresh whatever is asked.
        let codex = &Agent::presets()[1];
        assert_eq!(start_command(codex, true, ShellKind::PowerShell, 10), "codex");
    }

    #[test]
    fn shell_arguments_keep_the_prompt_after_the_agent() {
        assert_eq!(shell_arguments("pwsh.exe", None, false), vec!["-NoLogo"]);
        let args = shell_arguments("pwsh.exe", Some(&claude()), false);
        assert_eq!(args, vec!["-NoLogo", "-NoExit", "-Command", "claude"]);
        assert_eq!(shell_arguments("cmd.exe", Some(&claude()), false), vec!["/K", "claude"]);
        let bash = shell_arguments("/bin/bash", Some(&claude()), false);
        assert_eq!(bash, vec!["-l", "-i", "-c", "claude; exec /bin/bash -l"]);
        let spaced = shell_arguments(r"C:\Program Files\Git\bin\bash.exe", Some(&claude()), false);
        assert!(spaced[3].ends_with(r"exec 'C:\Program Files\Git\bin\bash.exe' -l"));
    }

    #[test]
    fn install_commands_by_shell() {
        let c = claude();
        assert!(c.install_command(ShellKind::PowerShell).unwrap().starts_with("irm https://claude.ai/install.ps1 | iex"));
        assert!(c.install_command(ShellKind::Cmd).is_none());
        assert!(Agent::presets()[1].install_command(ShellKind::PowerShell).unwrap().contains("npm install -g @openai/codex"));
        assert!(Agent::custom("aider --yes").install_command(ShellKind::PowerShell).is_none());
        assert_eq!(Agent::custom("aider --yes").program(), "aider");
    }

    #[test]
    fn claude_folder_names() {
        assert_eq!(claude_folder_name(r"C:\Users\me\my app"), "C--Users-me-my-app");
        assert_eq!(claude_folder_name("/Users/me/a.b"), "-Users-me-a-b");
        // An emoji is two UTF-16 units, so two dashes.
        assert_eq!(claude_folder_name("/a😀"), "-a--");
        let long = format!("/{}", "x".repeat(250));
        let name = claude_folder_name(&long);
        assert!(name.starts_with(&format!("-{}", "x".repeat(199))));
        assert_eq!(name, format!("{}-{}", &format!("-{}", "x".repeat(250))[..200], base36(claude_hash(&long))));
    }

    #[test]
    fn finds_conversations() {
        let home = tempfile::tempdir().unwrap();
        let folder = tempfile::tempdir().unwrap();
        let path = dunce::canonicalize(folder.path()).unwrap();
        assert!(!has_conversation(&claude(), &path, home.path()));
        let store = home.path().join(".claude/projects").join(claude_folder_name(&path.to_string_lossy()));
        std::fs::create_dir_all(&store).unwrap();
        std::fs::write(store.join("agent-1.jsonl"), "").unwrap();
        assert!(!has_conversation(&claude(), &path, home.path()));
        std::fs::write(store.join("abc.jsonl"), "").unwrap();
        assert!(has_conversation(&claude(), &path, home.path()));
        assert!(!has_conversation(&Agent::presets()[1], &path, home.path()));
    }
}
