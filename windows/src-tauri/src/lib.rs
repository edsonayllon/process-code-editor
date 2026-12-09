//! Process Code for Windows: the Rust side owns processes, files and git; the webview draws.

pub mod agent;
pub mod drafts;
pub mod files;
pub mod git;
pub mod latex;
pub mod markdown;
pub mod projects;
pub mod pty;
pub mod settings;
pub mod shell;
pub mod trash;
#[cfg(feature = "updater")]
pub mod updater;

use drafts::{Draft, Drafts};
use notify::{RecursiveMode, Watcher};
use serde::Serialize;
use settings::Settings;
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;
use tauri::ipc::{Channel, InvokeResponseBody};
use tauri::{AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};

pub struct AppState {
    sessions: pty::Sessions,
    /// Which window each terminal belongs to, so closing a window ends its terminals.
    owners: Mutex<HashMap<u32, String>>,
    drafts: Drafts,
    settings: Mutex<Settings>,
    settings_file: PathBuf,
    watchers: Mutex<HashMap<String, notify::RecommendedWatcher>>,
    /// Paths moved to the Recycle Bin, most recent last, for Undo.
    trashed: Mutex<Vec<String>>,
    /// The folder each workspace window is open on, by window label.
    open: Mutex<HashMap<String, String>>,
}

type Result<T> = std::result::Result<T, String>;

// MARK: Windows

fn window_label(prefix: &str, path: &str) -> String {
    let digest = Sha256::digest(drafts::path_key(path).as_bytes());
    let hex: String = digest.iter().take(8).map(|b| format!("{b:02x}")).collect();
    format!("{prefix}-{hex}")
}

fn encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

fn folder_name(path: &str) -> String {
    Path::new(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| path.to_string())
}

/// Opens the window for `folder`, or brings forward the one already open on it.
pub fn open_workspace(app: &AppHandle, folder: &Path) -> Result<()> {
    let folder = dunce::canonicalize(folder).map_err(|e| format!("{}: {e}", folder.display()))?;
    if !folder.is_dir() {
        return Err(format!("{} isn't a folder.", folder.display()));
    }
    let path = folder.to_string_lossy().into_owned();
    let label = window_label("ws", &path);
    if let Some(window) = app.get_webview_window(&label) {
        let _ = window.unminimize();
        return window.set_focus().map_err(|e| e.to_string());
    }
    {
        let state = app.state::<AppState>();
        let mut settings = state.settings.lock().unwrap();
        settings.remember_folder(&path, &settings::documents());
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as f64).unwrap_or(0.0);
        settings.last_opened.insert(drafts::path_key(&path), now);
        let _ = settings.save(&state.settings_file);
        state.open.lock().unwrap().insert(label.clone(), path.clone());
    }
    let url = format!("index.html?view=workspace&root={}", encode(&path));
    let window = WebviewWindowBuilder::new(app, &label, WebviewUrl::App(url.into()))
        .title(folder_name(&path))
        .inner_size(1280.0, 820.0)
        .min_inner_size(640.0, 420.0)
        .build()
        .map_err(|e| e.to_string())?;
    let _ = window.set_focus();
    let _ = app.emit("windows-changed", ());
    Ok(())
}

/// Opens a projects window (a new window on the Mac's ⇧⌘N).
pub fn open_projects(app: &AppHandle) -> Result<()> {
    let n = (0..).find(|i| app.get_webview_window(&format!("projects-{i}")).is_none()).unwrap_or(0);
    WebviewWindowBuilder::new(app, format!("projects-{n}"), WebviewUrl::App("index.html?view=projects".into()))
        .title("Process Code")
        .inner_size(760.0, 640.0)
        .min_inner_size(480.0, 360.0)
        .build()
        .map(|w| {
            let _ = w.set_focus();
        })
        .map_err(|e| e.to_string())
}

/// Opens what a command line names: a folder's window, or the projects window without one.
fn open_from_arguments(app: &AppHandle, args: &[String], cwd: &Path) {
    let folder = args.iter().skip(1).find(|a| !a.starts_with('-'));
    let result = match folder {
        Some(f) => {
            let p = Path::new(f);
            open_workspace(app, &if p.is_absolute() { p.to_path_buf() } else { cwd.join(p) })
        }
        None => open_projects(app),
    };
    if let Err(e) = result {
        eprintln!("{e}");
        let _ = open_projects(app);
    }
}

#[tauri::command]
fn open_folder(app: AppHandle, path: String) -> Result<()> {
    open_workspace(&app, Path::new(&path))
}

#[tauri::command]
fn new_window(app: AppHandle) -> Result<()> {
    open_projects(&app)
}

// MARK: Settings

#[tauri::command]
fn settings_get(state: State<AppState>) -> Settings {
    state.settings.lock().unwrap().clone()
}

#[tauri::command]
fn settings_set(app: AppHandle, state: State<AppState>, mut settings: Settings) -> Result<()> {
    let mut current = state.settings.lock().unwrap();
    // What the app itself keeps (folders opened, and when) is never taken from a window's copy,
    // which may be older than the last folder opened.
    settings.other_folders = current.other_folders.clone();
    settings.last_opened = current.last_opened.clone();
    *current = settings.clone();
    current.save(&state.settings_file).map_err(|e| e.to_string())?;
    let _ = app.emit("settings-changed", settings);
    Ok(())
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AgentInfo {
    presets: Vec<agent::Agent>,
    current: Option<agent::Agent>,
    shell: String,
}

#[tauri::command]
fn agents(state: State<AppState>) -> AgentInfo {
    let settings = state.settings.lock().unwrap();
    AgentInfo { presets: agent::Agent::presets(), current: settings.agent(), shell: pty::default_shell(Some(&settings.shell)) }
}

// MARK: Terminals

#[tauri::command]
#[allow(clippy::too_many_arguments)]
fn terminal_start(
    app: AppHandle,
    window: WebviewWindow,
    state: State<AppState>,
    root: String,
    with_agent: bool,
    started_with_folder: bool,
    cols: u16,
    rows: u16,
    output: Channel<InvokeResponseBody>,
) -> Result<pty::Started> {
    let (agent, shell, resume) = {
        let s = state.settings.lock().unwrap();
        let agent = if with_agent { s.agent() } else { None };
        // Only the tab the folder opened with carries on the conversation; a new agent tab starts fresh.
        let resume = started_with_folder
            && s.continue_conversation
            && agent.as_ref().is_some_and(|a| agent::has_conversation(a, Path::new(&root), &pty::home()));
        (agent, pty::default_shell(Some(&s.shell)), resume)
    };
    let label = window.label().to_string();
    let handle = app.clone();
    let started = state.sessions.start(Path::new(&root), agent.as_ref(), resume, &shell, cols, rows, output, move |id| {
        let state = handle.state::<AppState>();
        state.sessions.forget(id);
        let owner = state.owners.lock().unwrap().remove(&id);
        if let Some(window) = owner.and_then(|l| handle.get_webview_window(&l)) {
            let _ = window.emit_to(window.label(), "terminal-exit", id);
        }
    })?;
    state.owners.lock().unwrap().insert(started.id, label);
    Ok(started)
}

#[tauri::command]
fn terminal_write(state: State<AppState>, id: u32, data: String) -> Result<()> {
    state.sessions.write(id, data.as_bytes())
}

#[tauri::command]
fn terminal_resize(state: State<AppState>, id: u32, cols: u16, rows: u16) -> Result<()> {
    state.sessions.resize(id, cols, rows)
}

#[tauri::command]
fn terminal_close(state: State<AppState>, id: u32) {
    state.owners.lock().unwrap().remove(&id);
    state.sessions.close(id);
}

#[tauri::command]
async fn terminal_busy(app: AppHandle, id: u32) -> bool {
    tauri::async_runtime::spawn_blocking(move || app.state::<AppState>().sessions.is_busy(id)).await.unwrap_or(false)
}

/// Whether the agent's program is found by the shell its terminal runs; None if unknown.
#[tauri::command]
async fn agent_installed(app: AppHandle, root: String, program: String) -> Option<bool> {
    tauri::async_runtime::spawn_blocking(move || {
        let shell = pty::default_shell(Some(&app.state::<AppState>().settings.lock().unwrap().shell));
        pty::is_installed(&program, &shell, Path::new(&root))
    })
    .await
    .ok()
    .flatten()
}

// MARK: Files and git

#[tauri::command]
async fn files_list(root: String) -> Vec<String> {
    tauri::async_runtime::spawn_blocking(move || files::list(Path::new(&root))).await.unwrap_or_default()
}

#[tauri::command]
fn files_read_dir(dir: String) -> Vec<(String, bool)> {
    files::read_dir(Path::new(&dir))
}

#[tauri::command]
fn file_read(path: String) -> Result<files::Loaded> {
    files::read_text(Path::new(&path))
}

#[tauri::command]
fn file_write(path: String, text: String, crlf: bool) -> Result<Option<f64>> {
    files::write_text(Path::new(&path), &text, crlf)
}

#[tauri::command]
fn file_modified(path: String) -> Option<f64> {
    files::modified(Path::new(&path))
}

#[tauri::command]
fn file_exists(path: String) -> bool {
    Path::new(&path).exists()
}

#[tauri::command]
fn is_folder(path: String) -> bool {
    Path::new(&path).is_dir()
}

#[tauri::command]
async fn git_status(root: String) -> Option<git::GitStatus> {
    tauri::async_runtime::spawn_blocking(move || git::status(Path::new(&root), Some(Duration::from_secs(20))))
        .await
        .ok()
        .flatten()
}

/// Watches `root` and tells the window which paths changed, at most every quarter second.
#[tauri::command]
fn watch(window: WebviewWindow, state: State<AppState>, root: String) -> Result<()> {
    let label = window.label().to_string();
    let (tx, rx) = std::sync::mpsc::channel::<notify::Result<notify::Event>>();
    let mut watcher = notify::recommended_watcher(tx).map_err(|e| e.to_string())?;
    watcher.watch(Path::new(&root), RecursiveMode::Recursive).map_err(|e| e.to_string())?;
    std::thread::spawn(move || {
        while let Ok(first) = rx.recv() {
            let mut paths: Vec<String> = Vec::new();
            let mut take = |event: notify::Result<notify::Event>| {
                if let Ok(e) = event {
                    if matches!(e.kind, notify::EventKind::Access(_)) {
                        return;
                    }
                    paths.extend(e.paths.iter().map(|p| p.to_string_lossy().into_owned()));
                }
            };
            take(first);
            std::thread::sleep(Duration::from_millis(250));
            while let Ok(more) = rx.try_recv() {
                take(more);
            }
            // Git's own bookkeeping changes on every status call; only its index and HEAD matter.
            paths.retain(|p| {
                let p = p.replace('\\', "/");
                !p.contains("/.git/") || p.ends_with("/.git/index") || p.ends_with("/.git/HEAD") || p.contains("/.git/refs/")
            });
            paths.sort();
            paths.dedup();
            if !paths.is_empty() && window.emit_to(window.label(), "fs-changed", &paths).is_err() {
                break;
            }
        }
    });
    state.watchers.lock().unwrap().insert(label, watcher);
    Ok(())
}

// MARK: Drafts

#[tauri::command]
fn draft_write(state: State<AppState>, draft: Draft) -> bool {
    state.drafts.write(&draft)
}

#[tauri::command]
fn draft_remove(state: State<AppState>, path: String) {
    state.drafts.remove(&path)
}

#[tauri::command]
fn drafts_for_root(state: State<AppState>, root: String) -> Vec<Draft> {
    state.drafts.for_root(&root)
}

// MARK: LaTeX

#[tauri::command]
async fn latex_build(tex: String, root: String) -> latex::BuildResult {
    tauri::async_runtime::spawn_blocking(move || latex::build(Path::new(&tex), Path::new(&root)))
        .await
        .unwrap_or(latex::BuildResult { succeeded: false, log: "The build stopped unexpectedly.".into(), pdf: None })
}

#[tauri::command]
fn latex_pdf(tex: String) -> Option<String> {
    latex::existing_pdf(Path::new(&tex), None).map(|p| p.to_string_lossy().into_owned())
}

// MARK: Markdown, Recycle Bin, Explorer

#[tauri::command]
fn markdown_html(text: String) -> String {
    markdown::to_html(&text)
}

#[tauri::command]
fn trash_path(state: State<AppState>, path: String) -> Result<()> {
    trash::move_to_bin(Path::new(&path))?;
    state.trashed.lock().unwrap().push(path);
    Ok(())
}

/// Puts back the last thing moved to the Recycle Bin from here; its path, or None.
#[tauri::command]
fn trash_undo(state: State<AppState>) -> Result<Option<String>> {
    let Some(path) = state.trashed.lock().unwrap().pop() else { return Ok(None) };
    trash::restore(Path::new(&path))?;
    Ok(Some(path))
}

#[tauri::command]
fn trash_warnings(path: String) -> Vec<String> {
    trash::warnings(Path::new(&path))
}

#[tauri::command]
fn reveal(path: String) -> Result<()> {
    let mut cmd = if cfg!(windows) {
        let mut c = std::process::Command::new("explorer");
        c.arg(format!("/select,{path}"));
        c
    } else {
        let mut c = std::process::Command::new("open");
        c.args(["-R", &path]);
        c
    };
    cmd.spawn().map(|_| ()).map_err(|e| e.to_string())
}

#[tauri::command]
fn open_url(url: String) -> Result<()> {
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return Err("only web links".into());
    }
    let mut cmd = if cfg!(windows) {
        let mut c = shell::command("rundll32");
        c.args(["url.dll,FileProtocolHandler", &url]);
        c
    } else {
        let mut c = std::process::Command::new("open");
        c.arg(&url);
        c
    };
    cmd.spawn().map(|_| ()).map_err(|e| e.to_string())
}

// MARK: Projects

#[tauri::command]
async fn projects_list(app: AppHandle) -> Vec<projects::Project> {
    let (folder, others, opened) = {
        let s = app.state::<AppState>().settings.lock().unwrap().clone();
        (s.projects_folder(&settings::documents()), s.other_folders.clone(), s.last_opened.clone())
    };
    let mut list = tauri::async_runtime::spawn_blocking(move || projects::list(&folder, &others)).await.unwrap_or_default();
    let open = open_folders(app.state::<AppState>());
    for p in &mut list {
        let key = drafts::path_key(&p.path);
        p.last_opened = opened.get(&key).map(|ms| ms / 1000.0);
        p.is_open = open.iter().any(|o| drafts::path_key(o) == key);
    }
    list
}

/// The folders that have a window open, for the projects list's green dots.
#[tauri::command]
fn open_folders(state: State<AppState>) -> Vec<String> {
    state.open.lock().unwrap().values().cloned().collect()
}

#[tauri::command]
async fn projects_private(remotes: Vec<String>) -> HashMap<String, bool> {
    tauri::async_runtime::spawn_blocking(move || projects::private_flags(&remotes)).await.unwrap_or_default()
}

#[tauri::command]
fn projects_forget(state: State<AppState>, path: String) -> Result<()> {
    let mut s = state.settings.lock().unwrap();
    let key = drafts::path_key(&path);
    s.other_folders.retain(|f| drafts::path_key(f) != key);
    s.save(&state.settings_file).map_err(|e| e.to_string())
}

#[tauri::command]
async fn projects_trash_warnings(path: String) -> Vec<String> {
    tauri::async_runtime::spawn_blocking(move || projects::trash_warnings(Path::new(&path))).await.unwrap_or_default()
}

#[tauri::command]
async fn projects_trash(app: AppHandle, path: String) -> Result<()> {
    let state = app.state::<AppState>();
    let open: Vec<String> = state.open.lock().unwrap().values().cloned().collect();
    if let Some(window) = open.iter().find(|o| drafts::path_key(o) == drafts::path_key(&path) || drafts::is_inside(o, &path)) {
        return Err(if drafts::path_key(window) == drafts::path_key(&path) {
            "It's open in a window. Close the window first.".into()
        } else {
            format!("“{}” in it is open in a window. Close the window first.", folder_name(window))
        });
    }
    trash::move_to_bin(Path::new(&path))?;
    state.drafts.remove_under(&path, &open);
    state.settings.lock().unwrap().last_opened.remove(&drafts::path_key(&path));
    state.trashed.lock().unwrap().push(path);
    Ok(())
}

#[tauri::command]
async fn projects_clone(app: AppHandle, source: String, name: String) -> Result<String> {
    let folder = app.state::<AppState>().settings.lock().unwrap().projects_folder(&settings::documents());
    tauri::async_runtime::spawn_blocking(move || projects::clone(&folder, &source, &name)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn projects_create(app: AppHandle, name: String, publish: Option<String>) -> Result<String> {
    let folder = app.state::<AppState>().settings.lock().unwrap().projects_folder(&settings::documents());
    tauri::async_runtime::spawn_blocking(move || projects::create(&folder, &name, publish.as_deref()))
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn projects_publish(path: String, private: bool) -> Result<String> {
    tauri::async_runtime::spawn_blocking(move || projects::publish(Path::new(&path), private)).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn github_repos() -> Result<Vec<projects::RemoteRepo>> {
    tauri::async_runtime::spawn_blocking(projects::github_repos).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn github_state() -> projects::GitHubState {
    tauri::async_runtime::spawn_blocking(projects::github_state).await.unwrap_or(projects::GitHubState::Unknown)
}

#[tauri::command]
fn github_install_command() -> String {
    projects::gh_install_command()
}

/// Installs the GitHub CLI: winget on Windows (which may ask for permission), Homebrew elsewhere.
#[tauri::command]
async fn github_install() -> Result<()> {
    tauri::async_runtime::spawn_blocking(|| {
        let command = projects::gh_install_command();
        let parts: Vec<&str> = command.split_whitespace().collect();
        let result = shell::run(parts[0], &parts[1..], None, true, Some(Duration::from_secs(900)));
        match result.status {
            0 => Ok(()),
            shell::TIMED_OUT => Err("The install didn't finish in 15 minutes. Try again, or run it in a terminal: ".to_string() + &command),
            _ => {
                let tail: Vec<&str> = result.output.lines().rev().take(3).collect();
                Err(format!("It couldn't be installed: {}", tail.into_iter().rev().collect::<Vec<_>>().join(" ")))
            }
        }
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Signs the GitHub CLI in through the browser: gh hands out a one-time code and waits while it's
/// entered on GitHub's page. Run without a terminal gh doesn't open the page, so it's opened here,
/// and the code goes to the window ("github-code"); the outcome follows ("github-done").
#[tauri::command]
fn github_sign_in(window: WebviewWindow) -> Result<()> {
    use std::io::{BufRead, BufReader};
    let mut cmd = shell::command("gh");
    let mut env = shell::tool_environment();
    env.remove("GH_PROMPT_DISABLED");
    cmd.args(["auth", "login", "--web", "--hostname", "github.com", "--git-protocol", "https"])
        .env_clear()
        .envs(env)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| format!("The GitHub CLI couldn't start: {e}"))?;
    let (tx, rx) = std::sync::mpsc::channel::<String>();
    for pipe in [child.stdout.take().map(|p| Box::new(p) as Box<dyn std::io::Read + Send>), child.stderr.take().map(|p| Box::new(p) as Box<dyn std::io::Read + Send>)].into_iter().flatten() {
        let tx = tx.clone();
        std::thread::spawn(move || {
            for line in BufReader::new(pipe).lines().map_while(|l| l.ok()) {
                let _ = tx.send(line);
            }
        });
    }
    drop(tx);
    std::thread::spawn(move || {
        let mut said = Vec::new();
        let mut opened = false;
        let started = std::time::Instant::now();
        loop {
            match rx.recv_timeout(Duration::from_millis(500)) {
                Ok(line) => {
                    if !opened {
                        if let Some(code) = projects::device_code(&line) {
                            opened = true;
                            let _ = window.emit_to(window.label(), "github-code", code);
                            let _ = open_url("https://github.com/login/device".into());
                        }
                    }
                    said.push(line);
                }
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
                Err(_) if started.elapsed() > Duration::from_secs(900) => {
                    let _ = child.kill();
                    break;
                }
                Err(_) => {}
            }
        }
        let ok = child.wait().map(|s| s.success()).unwrap_or(false);
        if ok {
            shell::run("gh", &["auth", "setup-git"], None, true, Some(projects::GH_TIMEOUT));
        }
        let message = if ok { String::new() } else { format!("The sign-in didn't finish: {}", said.last().cloned().unwrap_or_default()) };
        let _ = window.emit_to(window.label(), "github-done", serde_json::json!({ "ok": ok, "message": message }));
    });
    Ok(())
}

/// What the window reports about itself, printed only when PROCESS_CODE_TRACE is set, so a trial
/// run can show the window and the backend working together without anyone looking at it.
#[tauri::command]
fn trace(window: WebviewWindow, message: String) {
    if std::env::var_os("PROCESS_CODE_TRACE").is_some() {
        eprintln!("[trace {}] {message}", window.label());
    }
}

// MARK: App

pub fn run() {
    // PROCESS_CODE_DATA points a trial run at settings and drafts of its own.
    let data_dir = std::env::var_os("PROCESS_CODE_DATA").or_else(|| std::env::var_os(if cfg!(windows) { "APPDATA" } else { "HOME" }))
        .map(PathBuf::from)
        .map(|d| if std::env::var_os("PROCESS_CODE_DATA").is_some() { d } else if cfg!(windows) { d.join("Process Code") } else { d.join(".process-code-dev") })
        .unwrap_or_else(|| PathBuf::from("Process Code"));
    let settings_file = data_dir.join("settings.json");
    let state = AppState {
        sessions: pty::Sessions::default(),
        owners: Mutex::new(HashMap::new()),
        drafts: Drafts::new(drafts::default_folder(&data_dir)),
        settings: Mutex::new(Settings::load(&settings_file)),
        settings_file,
        watchers: Mutex::new(HashMap::new()),
        trashed: Mutex::new(Vec::new()),
        open: Mutex::new(HashMap::new()),
    };

    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, cwd| {
            open_from_arguments(app, &args, Path::new(&cwd));
        }))
        .plugin(tauri_plugin_dialog::init());
    #[cfg(feature = "updater")]
    let builder = builder.plugin(tauri_plugin_updater::Builder::new().build()).manage(updater::Pending::default());
    builder
        .manage(state)
        .setup(|app| {
            let args: Vec<String> = std::env::args().collect();
            let cwd = std::env::current_dir().unwrap_or_default();
            open_from_arguments(app.handle(), &args, &cwd);
            #[cfg(feature = "updater")]
            updater::check_on_launch(app.handle().clone());
            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::Destroyed = event {
                let state = window.state::<AppState>();
                let label = window.label().to_string();
                state.watchers.lock().unwrap().remove(&label);
                if state.open.lock().unwrap().remove(&label).is_some() {
                    let _ = window.app_handle().emit("windows-changed", ());
                }
                let ids: Vec<u32> = {
                    let mut owners = state.owners.lock().unwrap();
                    let ids: Vec<u32> = owners.iter().filter(|(_, l)| **l == label).map(|(id, _)| *id).collect();
                    for id in &ids {
                        owners.remove(id);
                    }
                    ids
                };
                for id in ids {
                    state.sessions.close(id);
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            trace,
            open_folder,
            new_window,
            settings_get,
            settings_set,
            agents,
            terminal_start,
            terminal_write,
            terminal_resize,
            terminal_close,
            terminal_busy,
            agent_installed,
            files_list,
            files_read_dir,
            file_read,
            file_write,
            file_modified,
            file_exists,
            is_folder,
            git_status,
            watch,
            draft_write,
            draft_remove,
            drafts_for_root,
            markdown_html,
            latex_build,
            latex_pdf,
            trash_path,
            trash_undo,
            trash_warnings,
            reveal,
            open_url,
            projects_list,
            open_folders,
            projects_private,
            projects_forget,
            projects_trash_warnings,
            projects_trash,
            projects_clone,
            projects_create,
            projects_publish,
            github_repos,
            github_state,
            github_install_command,
            github_install,
            github_sign_in,
            #[cfg(feature = "updater")]
            updater::check_for_updates,
            #[cfg(feature = "updater")]
            updater::install_update,
        ])
        .build(tauri::generate_context!())
        .expect("Process Code couldn't start")
        .run(|app, event| {
            if let tauri::RunEvent::Exit = event {
                app.state::<AppState>().sessions.close_all();
                #[cfg(feature = "updater")]
                updater::install_pending(app);
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn labels_and_urls() {
        assert_eq!(window_label("ws", "/a/b"), window_label("ws", "/a/b/"));
        #[cfg(windows)]
        assert_eq!(window_label("ws", r"C:\A\b"), window_label("ws", r"c:/a/b/"));
        assert!(window_label("ws", "x").chars().all(|c| c.is_ascii_alphanumeric() || c == '-'));
        assert_eq!(encode(r"C:\My App"), "C%3A%5CMy%20App");
    }
}
