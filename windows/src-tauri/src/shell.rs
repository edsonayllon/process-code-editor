//! Runs tools (git, gh, latexmk) to completion without a console window, with a time limit.
//! The Mac app's `Shell.run`.

use std::collections::HashMap;
use std::io::Read;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

#[derive(Debug, Clone, PartialEq)]
pub struct Output {
    pub status: i32,
    pub output: String,
}

/// The status a tool stopped for taking too long gets, as `timeout(1)` gives.
pub const TIMED_OUT: i32 = 124;

/// The PATH a new process should get. A running GUI app keeps the PATH it started with, so a tool
/// that winget or an installer added since would not be found. On Windows the user's and the
/// machine's PATH are read again from the registry, with this process's own entries after them.
pub fn current_path() -> String {
    let inherited = std::env::var("PATH").unwrap_or_default();
    #[cfg(windows)]
    {
        let fresh = registry_path();
        if !fresh.is_empty() {
            return merge_paths(&fresh, &inherited, ';');
        }
    }
    inherited
}

/// `first` followed by the entries of `second` that it doesn't already have, compared as Windows
/// compares paths (case-insensitively, ignoring a trailing slash).
pub fn merge_paths(first: &str, second: &str, separator: char) -> String {
    let key = |s: &str| s.trim_end_matches(['\\', '/']).to_lowercase();
    let mut seen = std::collections::HashSet::new();
    let mut out: Vec<&str> = Vec::new();
    for entry in first.split(separator).chain(second.split(separator)) {
        if entry.is_empty() || !seen.insert(key(entry)) {
            continue;
        }
        out.push(entry);
    }
    out.join(&separator.to_string())
}

#[cfg(windows)]
fn registry_path() -> String {
    use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    use winreg::RegKey;
    let read = |hive, key: &str| -> String {
        RegKey::predef(hive)
            .open_subkey(key)
            .and_then(|k| k.get_value::<String, _>("Path"))
            .map(|value| expand_env(&value))
            .unwrap_or_default()
    };
    let machine = read(HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment");
    let user = read(HKEY_CURRENT_USER, "Environment");
    // Windows puts the machine's entries first.
    merge_paths(&machine, &user, ';')
}

/// Expands `%NAME%` from this process's environment, as REG_EXPAND_SZ values need.
pub fn expand_env(value: &str) -> String {
    let mut out = String::new();
    let mut rest = value;
    while let Some(start) = rest.find('%') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        match after.find('%') {
            Some(end) => {
                let name = &after[..end];
                match std::env::var(name) {
                    Ok(v) if !name.is_empty() => out.push_str(&v),
                    _ => {
                        out.push('%');
                        out.push_str(name);
                        out.push('%');
                    }
                }
                rest = &after[end + 1..];
            }
            None => {
                out.push('%');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

/// The environment for tools run from here: nothing may stop to ask a question or take git's
/// index lock.
pub fn tool_environment() -> HashMap<String, String> {
    let mut env: HashMap<String, String> = std::env::vars().collect();
    env.insert("PATH".into(), current_path());
    env.insert("GIT_TERMINAL_PROMPT".into(), "0".into());
    env.insert("GIT_OPTIONAL_LOCKS".into(), "0".into());
    env.insert("GH_PROMPT_DISABLED".into(), "1".into());
    env.insert("NO_COLOR".into(), "1".into());
    env
}

/// A command that never opens a console window on Windows.
pub fn command(program: &str) -> Command {
    #[allow(unused_mut)]
    let mut command = Command::new(resolve(program));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    command
}

/// Finds `program` on the current PATH, trying Windows' executable extensions, so a tool
/// installed since the app started is found. Falls back to the bare name.
pub fn resolve(program: &str) -> String {
    if Path::new(program).components().count() > 1 {
        return program.to_string();
    }
    let path = current_path();
    let separator = if cfg!(windows) { ';' } else { ':' };
    let extensions: Vec<String> = if cfg!(windows) {
        std::env::var("PATHEXT")
            .unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".into())
            .split(';')
            .filter(|e| !e.is_empty())
            .map(|e| e.to_lowercase())
            .collect()
    } else {
        vec![String::new()]
    };
    for dir in path.split(separator).filter(|d| !d.is_empty()) {
        for ext in &extensions {
            let candidate = Path::new(dir).join(format!("{program}{ext}"));
            if candidate.is_file() {
                return candidate.to_string_lossy().into_owned();
            }
        }
    }
    program.to_string()
}

/// Runs `program` to completion and returns what it printed: stdout and stderr together, or with
/// `merge_errors` off, stdout alone (stderr alone if it failed). A tool still running after
/// `timeout` is stopped and the result has status 124.
pub fn run(program: &str, args: &[&str], dir: Option<&Path>, merge_errors: bool, timeout: Option<Duration>) -> Output {
    let mut cmd = command(program);
    cmd.args(args)
        .envs(tool_environment())
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(dir) = dir {
        cmd.current_dir(dir);
    }
    let mut child = match cmd.spawn() {
        Ok(child) => child,
        Err(error) => return Output { status: -1, output: format!("{program}: {error}") },
    };
    // Drain both pipes on their own threads so a chatty stderr can't block the child.
    let mut stdout = child.stdout.take().unwrap();
    let mut stderr = child.stderr.take().unwrap();
    let out_thread = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = stdout.read_to_end(&mut buf);
        buf
    });
    let err_thread = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = stderr.read_to_end(&mut buf);
        buf
    });

    let (tx, rx) = mpsc::channel();
    let status = match timeout {
        None => child.wait().ok(),
        Some(limit) => {
            let started = std::time::Instant::now();
            loop {
                match child.try_wait() {
                    Ok(Some(status)) => break Some(status),
                    Ok(None) if started.elapsed() >= limit => {
                        let _ = child.kill();
                        let _ = child.wait();
                        let _ = tx.send(());
                        break None;
                    }
                    Ok(None) => std::thread::sleep(Duration::from_millis(15)),
                    Err(_) => break None,
                }
            }
        }
    };
    let out = out_thread.join().unwrap_or_default();
    let err = err_thread.join().unwrap_or_default();
    if rx.try_recv().is_ok() {
        let secs = timeout.map(|t| t.as_secs()).unwrap_or(0);
        return Output { status: TIMED_OUT, output: format!("{program} didn't answer within {secs} seconds and was stopped.") };
    }
    let code = status.and_then(|s| s.code()).unwrap_or(-1);
    let text = if merge_errors {
        let mut all = out;
        all.extend(err);
        all
    } else if code != 0 {
        err
    } else {
        out
    };
    Output { status: code, output: String::from_utf8_lossy(&text).into_owned() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merge_keeps_order_and_drops_repeats() {
        assert_eq!(merge_paths(r"C:\A;C:\B\", r"c:\b;C:\C;;", ';'), r"C:\A;C:\B\;C:\C");
    }

    #[test]
    fn expands_known_variables_only() {
        std::env::set_var("PC_TEST_HOME", r"C:\Users\me");
        assert_eq!(expand_env(r"%PC_TEST_HOME%\bin;%NOPE_PC%;50%"), r"C:\Users\me\bin;%NOPE_PC%;50%");
    }

    #[cfg(unix)]
    #[test]
    fn runs_and_times_out() {
        let ok = run("sh", &["-c", "echo hi; echo err >&2"], None, true, None);
        assert_eq!(ok.status, 0);
        assert!(ok.output.contains("hi") && ok.output.contains("err"));
        let failed = run("sh", &["-c", "echo out; echo bad >&2; exit 3"], None, false, None);
        assert_eq!((failed.status, failed.output.trim()), (3, "bad"));
        let slow = run("sh", &["-c", "sleep 5"], None, true, Some(Duration::from_millis(200)));
        assert_eq!(slow.status, TIMED_OUT);
    }
}
