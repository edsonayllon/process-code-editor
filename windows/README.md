# Process Code for Windows

The same editor as the Mac app, for Windows 10 and 11: the agent's terminal, the file tree with git
status, the editor, drafts that survive a crash, the projects window and the previews. It isn't a
recompile of the Mac app. AppKit, SwiftUI and SwiftTerm don't exist on Windows, so this is a second
front end built with [Tauri 2](https://tauri.app): Rust owns the processes, files and git, and the
window is drawn by the WebView2 that ships with Windows. The terminal is
[xterm.js](https://xtermjs.org) on ConPTY (through `portable-pty`), and the editor is
[CodeMirror 6](https://codemirror.net), coloured by a line-for-line port of the Mac's `Syntax.swift`
(`src/syntax.ts`). The Mac app's tests are the spec. Where a Windows behaviour has a Mac test, the
matching Rust or TypeScript test is beside the code.

## Build

Needs Node 24, Rust stable with the MSVC toolchain (`rustup default stable-msvc`), and Visual
Studio's C++ build tools (Tauri's [prerequisites](https://tauri.app/start/prerequisites/)).

```powershell
cd windows
npm ci
npm run tauri dev                 # runs it, reloading the window as the front end changes
pwsh scripts\build.ps1 -Install   # builds the installer (build\ProcessCode-Setup.exe) and installs it
npm test                          # the front end's tests (syntax, keyboard)
npm run build; cd src-tauri; cargo test   # the Rust tests; cargo needs the built front end in dist\
```

A local build is version 0.0.0 and unsigned, so it never updates itself and SmartScreen may warn the
first time. Open a folder from the projects window, by dropping it on the window, or from a shell:
`ProcessCode C:\path\to\folder`. A second launch hands its folder to the running app.

Most of this also builds and runs on a Mac (`npm run tauri dev`), which is how it was written. From a
Mac, the Windows-only code type-checks with `rustup target add x86_64-pc-windows-msvc`, LLVM's
`llvm-rc` on the PATH (`brew install llvm`), and
`cargo check --target x86_64-pc-windows-msvc --no-default-features`. That leaves out the updater,
whose TLS needs the Windows SDK's headers. The whole installer also cross-builds on a Mac, unsigned:
`brew install llvm nsis`, `cargo install --locked cargo-xwin`, then with LLVM on the PATH,
`XWIN_ACCEPT_LICENSE=1 npx tauri build --runner cargo-xwin --target x86_64-pc-windows-msvc`
(the first run downloads Microsoft's SDK and runtime, about 1 GB, under their licence). The
front end alone opens in a browser with sample data, for looking at the layout:
`npm run dev`, then `http://localhost:1420/?view=workspace&root=C:%5Cdemo&open=README.md&mode=split`
(or `?view=projects`, and `&appearance=dark`).

## How it maps onto Windows

| Mac | Windows |
| --- | --- |
| zsh login shell, agent then `exec $SHELL -l` | PowerShell 7 if installed, else Windows PowerShell, with `-NoExit -Command <agent>`. Settings can choose Command Prompt or Git Bash |
| Claude Code's `--continue`, starting fresh when there's nothing to continue | The same, written for each shell (`src-tauri/src/agent.rs`) |
| Install buttons: Anthropic's installer, Homebrew or npm | `irm https://claude.ai/install.ps1 \| iex`; npm for Codex and Gemini, with Node from winget if it's missing; winget for the GitHub CLI |
| A busy tab: the terminal's foreground process group | The shell has a child process |
| `/usr/bin/env` and Homebrew's PATH | Tools found on the PATH read again from the registry, so something just installed is found without a restart; no console window flashes |
| FSEvents, the Trash | `ReadDirectoryChangesW` (`notify`), the Recycle Bin (`trash`), with Ctrl+Z to restore |
| `~/Library/Application Support/Process Code` | `%APPDATA%\Process Code` (settings.json, Drafts) |
| cmark-gfm, PDFKit, AVKit | comrak, WebView2's PDF viewer and `<video>` |
| Sparkle, Developer ID, notarisation | Tauri's updater with its own key, Authenticode |
| `~/Documents/GitHub` | `Documents\GitHub`, wherever OneDrive keeps Documents |

Files keep their line endings: a CRLF file is saved as CRLF.

## Shortcuts

The Mac's ⌘ is Ctrl, and ⇧⌘ is Ctrl+Shift. But Ctrl+letter also drives a shell and the agent
(Ctrl+C, D, R, K, W, and Claude Code's Ctrl+B, O and J), so **in the terminal every plain Ctrl+letter
goes to the terminal**. Each command has a Ctrl+Shift form that works there too, as Windows
Terminal's do; Ctrl+, (Settings), Ctrl+Tab, Ctrl+= and Ctrl+− work everywhere. One table decides all
of this: `src/keymap.ts`.

| Action | Keys | In the terminal |
| --- | --- | --- |
| Fill the window with the terminal / back | Ctrl+J | Ctrl+Shift+J |
| Hide or show the terminal | Ctrl+\` | Ctrl+\` |
| Hide or show the sidebar | Ctrl+B | Ctrl+Shift+B |
| Hide or show the margins | Ctrl+Shift+M | Ctrl+Shift+M |
| Files / Changes | Ctrl+Shift+G | Ctrl+Shift+G |
| Go to file | Ctrl+P | Ctrl+Shift+P |
| Start the agent in a new tab | Ctrl+Shift+A | Ctrl+Shift+A |
| New terminal tab | Ctrl+T | Ctrl+Shift+T |
| Clear the terminal | | Ctrl+Shift+K |
| Next / previous tab (of the focused pane) | Ctrl+Tab / Ctrl+Shift+Tab | the same |
| Copy / paste | | Ctrl+Shift+C / Ctrl+Shift+V; Ctrl+C copies a selection, Ctrl+V pastes text |
| Source, side by side, preview | Ctrl+Shift+V | |
| Move the tab to the side / close the side | Ctrl+\\ | |
| Save | Ctrl+S | |
| Close tab / close window | Ctrl+W / Ctrl+Shift+W | Ctrl+Shift+W |
| Toggle comment | Ctrl+/ | |
| Bigger / smaller text | Ctrl+= / Ctrl+− | the same |
| New window (the projects list) | Ctrl+Shift+N | Ctrl+Shift+N |
| Open any folder | Ctrl+O | Ctrl+Shift+O |
| Settings | Ctrl+, | Ctrl+, |
| Full screen | F11 | F11 |

Shift+Enter starts a new line in an agent's prompt. Agents paste images from the clipboard on their
own key (Alt+V for Claude Code on Windows).

## Release

Windows releases are cut by hand on the Windows PC, never in CI, like the Mac's. The Mac's
`scripts/release.sh` decides the version, tags `vX.Y.Z` and publishes the GitHub release. Then, on the
PC:

```powershell
git switch release; git pull
pwsh windows\scripts\release.ps1 -DryRun   # checks everything, builds nothing
pwsh windows\scripts\release.ps1           # tests, builds at the tag's version, signs, uploads
git switch main
```

It attaches `ProcessCode-Setup.exe` and `latest.json` (the feed installed copies read at
`releases/latest/download/latest.json`) to the release. Until it has run, the newest release has no
feed and Windows copies just don't see an update, so run it right after each Mac release. Both apps
share one version, so a `fix:` that only touches one app still releases both.

It refuses to run until three things are set up, once per PC:

1. **The updater key.** `npx tauri signer generate -w $env:USERPROFILE\.tauri\process-code.key`, once,
   ever. The public half goes in `plugins.updater.pubkey` in `src-tauri/tauri.conf.json`, which is
   committed. **Keep a copy of the private key somewhere safe.** Every installed copy accepts only
   updates signed with it.
2. **Authenticode signing**, so SmartScreen and Defender trust the installer. Put the signing command
   in `PC_SIGN_COMMAND`, with `%1` for the file, e.g. a `signtool sign …` line for a certificate, or
   Azure Trusted Signing's.
3. PowerShell 7, Node, Rust and a signed-in GitHub CLI.

Every slow step has a time limit and the run stops after an hour, so a stuck step fails in minutes.

## First run on the Windows PC

Nothing here could be tried on the Mac this was written on. Check each one the first time it's
built on Windows:

- [ ] `npm run tauri dev` starts; `cargo test` passes on Windows (the pty tests are Unix-only for now).
      With `PROCESS_CODE_TRACE=1` set, the app prints what each window reports (its folder, the
      terminal starting and its first output, the files and git status).
- [ ] `pwsh scripts\release.ps1 -DryRun` parses and runs its checks. Neither script has been run
      by PowerShell yet.
- [ ] Open a repository that has a Claude Code conversation: the agent tab carries it on
      (`claude --continue`). In a folder without one, it starts fresh within a few seconds.
- [ ] `%USERPROFILE%\.claude\projects` really names the folder `C--Users-…`, which is what the check
      for an earlier conversation looks for (`agent::claude_folder_name`).
- [ ] Ctrl+C, Ctrl+B, Ctrl+O and Ctrl+J reach the agent; Ctrl+Shift+J fills the window from inside
      the terminal; Shift+Enter makes a new line in Claude Code's prompt; Ctrl+V pastes text; Alt+V
      pastes an image into Claude Code.
- [ ] Ctrl+V and Ctrl+Shift+V paste without WebView2 asking for clipboard permission. If it asks,
      switch the terminal to Tauri's clipboard plugin.
- [ ] Typing `exit` in a tab says the shell has exited (ConPTY's exit is watched on the process).
- [ ] Closing a busy tab asks first. Afterwards Task Manager shows no `claude.exe` or `node.exe` left
      over, and the same after closing the window.
- [ ] Without the agent installed, the tab's Install button runs the PowerShell installer in the tab
      and the agent starts. Codex installs Node with winget first if it's missing.
- [ ] Install GitHub CLI in the projects window: winget's permission prompt appears even though the
      app has no console, and gh is found afterwards without restarting the app. Sign In to GitHub
      opens the device page with the code on the clipboard.
- [ ] No console window flashes while the tree refreshes.
- [ ] Edit a file: the tree marks it M. End Process Code in Task Manager and open the folder again: the
      unsaved text is back. Change the file on disk meanwhile: Keep Mine / Reload appears.
- [ ] A CRLF file is still CRLF after saving. Saving a file another program has open still works.
- [ ] Drop files from Explorer on the terminal: their paths are typed. Drag a row from the sidebar to
      the terminal: the same.
- [ ] Projects window: repositories with branch, changes, ahead/behind and locks; Clone, New Repo,
      Publish, Move to Recycle Bin, then Ctrl+Z puts it back.
- [ ] Markdown (source, split, preview), PDF, image and video previews. A README containing
      `<img src=x onerror=alert(1)>` does nothing: the preview shares a window that can type into
      terminals, so the content security policy is the only guard.
- [ ] Once there's a signed release: an update found at launch installs when the app quits, and the
      app doesn't then start again by itself (Sparkle doesn't); Check for Updates… offers to install
      at once and restarts.
- [ ] Switching tabs and Source/Split/Preview keeps an editor's undo, caret and scroll position.
- [ ] Saving a `.tex` file builds it with MiKTeX's or TeX Live's latexmk and shows the PDF beside
      it; a failed build shows "Build failed" in the bar, and clicking it shows the errors.
- [ ] Two videos side by side: the play button starts both from the same moment, the other takes
      both back to the start, and a video rendered again shows at the same place.
- [ ] Right-clicking a folder in Explorer (and a folder's background) offers "Open with Process
      Code", and uninstalling removes it.
- [ ] The projects list puts a green dot on folders with a window open, and choosing one brings that
      window forward.
- [ ] After five minutes idle with one folder open, note the installer's size and the total memory of
      ProcessCode and its WebView2 processes in Task Manager. The aim is under 10 MB and 150 MB.

## Differences from the Mac app

The window keeps Windows' own title bar, with its minimise, maximise and close buttons, rather than
drawing the Mac's bar into it. LaTeX builds with whatever `latexmk` is on the PATH (MiKTeX or TeX
Live), or with the project's LaTeX Workshop recipe.
