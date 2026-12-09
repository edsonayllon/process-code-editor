//! Terminal sessions: a shell on a pseudo console (ConPTY on Windows), its output streamed to the
//! window's xterm.js. The process half of the Mac app's `TerminalSession.swift`.

use crate::agent::{self, Agent, ShellKind};
use crate::shell;
use portable_pty::{native_pty_system, Child, CommandBuilder, MasterPty, PtySize};
use serde::Serialize;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tauri::ipc::{Channel, InvokeResponseBody};

pub struct Session {
    master: Box<dyn MasterPty + Send>,
    writer: Box<dyn Write + Send>,
    child: Box<dyn Child + Send + Sync>,
    pub shell_pid: Option<u32>,
}

#[derive(Default)]
pub struct Sessions {
    next: AtomicU32,
    map: Mutex<HashMap<u32, Arc<Mutex<Session>>>>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Started {
    pub id: u32,
    pub title: String,
    pub shell: String,
    /// The command that installs the agent here, if this tab's agent can be installed from it.
    pub install_command: Option<String>,
}

/// The shell terminals run: the one chosen in Settings, else PowerShell 7 if it's installed,
/// else Windows PowerShell. On other systems (developing on a Mac), the user's shell.
pub fn default_shell(chosen: Option<&str>) -> String {
    if let Some(c) = chosen.filter(|c| !c.trim().is_empty()) {
        return shell::resolve(c.trim());
    }
    if cfg!(windows) {
        let pwsh = shell::resolve("pwsh");
        if Path::new(&pwsh).is_file() {
            return pwsh;
        }
        return shell::resolve("powershell");
    }
    std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into())
}

pub fn home() -> PathBuf {
    std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

/// The environment for a shell: this app's, minus what belongs to whatever started the app, plus
/// what a terminal is expected to set.
pub fn environment(base: HashMap<String, String>, kind: ShellKind) -> HashMap<String, String> {
    let mut env: HashMap<String, String> = base
        .into_iter()
        .filter(|(k, _)| {
            let upper = k.to_uppercase();
            !upper.starts_with("CLAUDE") && !upper.starts_with("VSCODE") && !upper.starts_with("TERM_PROGRAM") && upper != "TERM_SESSION_ID"
        })
        .collect();
    // Windows keeps "Path"; replace whichever spelling is there.
    let path_key = env.keys().find(|k| k.eq_ignore_ascii_case("PATH")).cloned().unwrap_or_else(|| "PATH".into());
    env.insert(path_key, shell::current_path());
    if kind == ShellKind::Posix {
        env.insert("TERM".into(), "xterm-256color".into());
        env.entry("LANG".into()).or_insert_with(|| "en_US.UTF-8".into());
    }
    env.insert("COLORTERM".into(), "truecolor".into());
    env.insert("TERM_PROGRAM".into(), "ProcessCode".into());
    env
}

impl Sessions {
    #[allow(clippy::too_many_arguments)]
    pub fn start(
        &self,
        directory: &Path,
        agent: Option<&Agent>,
        resume: bool,
        shell_program: &str,
        cols: u16,
        rows: u16,
        output: Channel<InvokeResponseBody>,
        on_exit: impl FnOnce(u32) + Send + 'static,
    ) -> Result<Started, String> {
        let kind = ShellKind::of(shell_program);
        let pty = native_pty_system()
            .openpty(PtySize { rows: rows.max(2), cols: cols.max(2), pixel_width: 0, pixel_height: 0 })
            .map_err(|e| e.to_string())?;
        let mut cmd = CommandBuilder::new(shell_program);
        cmd.args(agent::shell_arguments(shell_program, agent, resume));
        cmd.cwd(directory);
        cmd.env_clear();
        for (k, v) in environment(std::env::vars().collect(), kind) {
            cmd.env(k, v);
        }
        let child = pty.slave.spawn_command(cmd).map_err(|e| format!("{shell_program}: {e}"))?;
        drop(pty.slave);
        let shell_pid = child.process_id();
        let mut reader = pty.master.try_clone_reader().map_err(|e| e.to_string())?;
        let writer = pty.master.take_writer().map_err(|e| e.to_string())?;

        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let session = Arc::new(Mutex::new(Session { master: pty.master, writer, child, shell_pid }));
        self.map.lock().unwrap().insert(id, session.clone());

        // Output goes to the window as raw bytes; xterm.js decodes UTF-8 across chunks itself.
        let (drained_tx, drained_rx) = std::sync::mpsc::channel::<()>();
        std::thread::spawn(move || {
            let mut buf = [0u8; 16 * 1024];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        if output.send(InvokeResponseBody::Raw(buf[..n].to_vec())).is_err() {
                            break;
                        }
                    }
                }
            }
            let _ = drained_tx.send(());
        });

        // The end of a session is the shell exiting, not the end of its output: ConPTY keeps the
        // output open until the pseudo console is closed. So the child is watched, and once it has
        // exited (or was killed by `close`), the last output is given a moment to arrive, then the
        // session is let go, which closes the pseudo console and ends the reader.
        std::thread::spawn(move || {
            loop {
                std::thread::sleep(std::time::Duration::from_millis(200));
                let exited = match session.lock() {
                    Ok(mut s) => !matches!(s.child.try_wait(), Ok(None)),
                    Err(_) => true,
                };
                if exited {
                    break;
                }
            }
            let _ = drained_rx.recv_timeout(std::time::Duration::from_millis(400));
            on_exit(id);
            drop(session);
        });

        let title = agent.map(|a| a.name.clone()).unwrap_or_else(|| agent::stem(shell_program));
        Ok(Started {
            id,
            title,
            shell: shell_program.to_string(),
            install_command: agent.and_then(|a| a.install_command(kind)),
        })
    }

    fn get(&self, id: u32) -> Option<Arc<Mutex<Session>>> {
        self.map.lock().unwrap().get(&id).cloned()
    }

    pub fn write(&self, id: u32, data: &[u8]) -> Result<(), String> {
        let session = self.get(id).ok_or("no such terminal")?;
        let mut s = session.lock().unwrap();
        s.writer.write_all(data).and_then(|_| s.writer.flush()).map_err(|e| e.to_string())
    }

    pub fn resize(&self, id: u32, cols: u16, rows: u16) -> Result<(), String> {
        let session = self.get(id).ok_or("no such terminal")?;
        let s = session.lock().unwrap();
        s.master
            .resize(PtySize { rows: rows.max(2), cols: cols.max(2), pixel_width: 0, pixel_height: 0 })
            .map_err(|e| e.to_string())
    }

    /// Ends the session's shell and everything it started; the watcher then lets the session go.
    pub fn close(&self, id: u32) {
        if let Some(session) = self.map.lock().unwrap().remove(&id) {
            let mut s = session.lock().unwrap();
            if let Some(pid) = s.shell_pid {
                kill_tree(pid);
            }
            let _ = s.child.kill();
        }
    }

    pub fn close_all(&self) {
        let ids: Vec<u32> = self.map.lock().unwrap().keys().copied().collect();
        for id in ids {
            self.close(id);
        }
    }

    pub fn forget(&self, id: u32) {
        self.map.lock().unwrap().remove(&id);
    }

    /// True while something other than the shell's prompt is running (an agent, a server, a
    /// build): the shell has a child process. Windows has no foreground process group to ask.
    pub fn is_busy(&self, id: u32) -> bool {
        let Some(pid) = self.get(id).and_then(|s| s.lock().unwrap().shell_pid) else { return false };
        has_children(pid)
    }
}

/// Ends a process and everything below it, so closing a tab never leaves an agent running.
pub fn kill_tree(pid: u32) {
    #[cfg(windows)]
    {
        let _ = shell::command("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).output();
    }
    #[cfg(not(windows))]
    {
        use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, System};
        let mut system = System::new();
        system.refresh_processes_specifics(ProcessesToUpdate::All, true, ProcessRefreshKind::nothing());
        let mut doomed = vec![sysinfo::Pid::from_u32(pid)];
        let mut i = 0;
        while i < doomed.len() {
            let parent = doomed[i];
            doomed.extend(system.processes().values().filter(|p| p.parent() == Some(parent)).map(|p| p.pid()));
            i += 1;
        }
        for pid in doomed.iter().skip(1).rev() {
            if let Some(p) = system.process(*pid) {
                p.kill();
            }
        }
    }
}

pub fn has_children(pid: u32) -> bool {
    use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, RefreshKind, System};
    let system = System::new_with_specifics(RefreshKind::nothing().with_processes(ProcessRefreshKind::nothing()));
    let mut system = system;
    system.refresh_processes_specifics(ProcessesToUpdate::All, true, ProcessRefreshKind::nothing());
    let parent = sysinfo::Pid::from_u32(pid);
    system.processes().values().any(|p| p.parent() == Some(parent))
}

/// Whether the shell, started as its terminal would be, finds `program`; None if it couldn't say
/// within 15 seconds.
pub fn is_installed(program: &str, shell_program: &str, directory: &Path) -> Option<bool> {
    let args = agent::which_arguments(shell_program, program);
    let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
    let result = shell::run(shell_program, &arg_refs, Some(directory), true, Some(std::time::Duration::from_secs(15)));
    match result.status {
        0 => Some(true),
        1 | 127 => Some(false),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn environment_drops_the_launchers_variables() {
        let base: HashMap<String, String> = [
            ("CLAUDECODE", "1"),
            ("VSCODE_PID", "2"),
            ("TERM_PROGRAM", "vscode"),
            ("Path", "x"),
            ("HOMEDRIVE", "C:"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        let env = environment(base, ShellKind::PowerShell);
        assert!(!env.contains_key("CLAUDECODE") && !env.contains_key("VSCODE_PID"));
        assert_eq!(env["TERM_PROGRAM"], "ProcessCode");
        assert!(env.contains_key("Path") && !env.contains_key("PATH"));
        assert!(!env.contains_key("TERM"));
        assert_eq!(environment(HashMap::new(), ShellKind::Posix)["TERM"], "xterm-256color");
    }

    /// The whole path a terminal takes: spawn on a pty, type into it, read its output from the
    /// channel the window listens on, resize it, and see it exit.
    #[cfg(unix)]
    #[test]
    fn a_session_runs_end_to_end() {
        let sessions = Sessions::default();
        let (tx, rx) = std::sync::mpsc::channel::<Vec<u8>>();
        let tx = Mutex::new(tx);
        let channel = Channel::new(move |body| {
            if let InvokeResponseBody::Raw(bytes) = body {
                let _ = tx.lock().unwrap().send(bytes);
            }
            Ok(())
        });
        let (exit_tx, exit_rx) = std::sync::mpsc::channel::<u32>();
        let dir = tempfile::tempdir().unwrap();
        let started = sessions.start(dir.path(), None, false, "/bin/sh", 80, 24, channel, move |id| exit_tx.send(id).unwrap()).unwrap();
        assert_eq!(started.title, "sh");
        sessions.write(started.id, b"echo pc-$((40+2))\n").unwrap();
        let mut seen = String::new();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while !seen.contains("pc-42") && std::time::Instant::now() < deadline {
            if let Ok(bytes) = rx.recv_timeout(std::time::Duration::from_millis(200)) {
                seen.push_str(&String::from_utf8_lossy(&bytes));
            }
        }
        assert!(seen.contains("pc-42"), "output was {seen:?}");
        sessions.resize(started.id, 100, 30).unwrap();
        assert!(!sessions.is_busy(started.id));
        sessions.write(started.id, b"sleep 5\n").unwrap();
        std::thread::sleep(std::time::Duration::from_millis(500));
        assert!(sessions.is_busy(started.id));
        sessions.close(started.id);
        assert_eq!(exit_rx.recv_timeout(std::time::Duration::from_secs(5)).unwrap(), started.id);
    }

    #[cfg(unix)]
    #[test]
    fn exiting_the_shell_ends_the_session() {
        let sessions = Sessions::default();
        let channel = Channel::new(|_| Ok(()));
        let (exit_tx, exit_rx) = std::sync::mpsc::channel::<u32>();
        let dir = tempfile::tempdir().unwrap();
        let started = sessions.start(dir.path(), None, false, "/bin/sh", 80, 24, channel, move |id| exit_tx.send(id).unwrap()).unwrap();
        sessions.write(started.id, b"exit\n").unwrap();
        assert_eq!(exit_rx.recv_timeout(std::time::Duration::from_secs(5)).unwrap(), started.id);
    }

    #[cfg(unix)]
    #[test]
    fn a_shell_runs_and_reports_children() {
        let me = std::process::id();
        let mut child = std::process::Command::new("sleep").arg("2").spawn().unwrap();
        assert!(has_children(me));
        child.kill().unwrap();
        child.wait().unwrap();
        assert_eq!(is_installed("sh", "/bin/sh", Path::new("/")), Some(true));
        assert_eq!(is_installed("surely-not-a-program-pc", "/bin/sh", Path::new("/")), Some(false));
    }
}
