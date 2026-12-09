<script lang="ts">
  // A folder's window: sidebar, editor panes and the terminal. The Mac app's WorkspaceView.
  import { onMount } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { getCurrentWebview } from "@tauri-apps/api/webview";
  import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
  import { open as pickFolder } from "@tauri-apps/plugin-dialog";
  import { api, type Settings } from "./api";
  import { ask, tell } from "./questions.svelte";
  import { commandFor, type Command, type Where } from "./keymap";
  import Icon from "./Icon.svelte";
  import Pane from "./Pane.svelte";
  import Sidebar from "./Sidebar.svelte";
  import SettingsSheet from "./SettingsSheet.svelte";
  import Terminal from "./Terminal.svelte";
  import { applyAppearance } from "./theme";
  import { hasPreview, isTeX, Workspace } from "./workspace.svelte";

  let { root }: { root: string } = $props();
  const ws = new Workspace(root);
  const win = getCurrentWindow();

  let settingsOpen = $state(false);
  let barsShown = $state(true);
  let fullScreen = $state(false);

  const activeDoc = $derived(ws.doc(ws.active));
  const sideDoc = $derived(ws.doc(ws.side));
  const focusedDoc = $derived(ws.focusedPane === "side" ? sideDoc : activeDoc);
  const editorShown = $derived(!ws.terminalFull && (ws.docs.length > 0 || !ws.terminalShown));
  const focusMode = $derived(ws.focusMode);

  $effect(() => {
    const dirty = ws.docs.some((d) => d.dirty);
    win.setTitle(`${dirty ? "● " : ""}${activeDoc ? activeDoc.name + " — " : ""}${ws.name}`);
  });
  $effect(() => applyAppearance(ws.settings?.appearance));
  // In focus mode the bars fade until the pointer goes to the top.
  $effect(() => {
    if (!focusMode) barsShown = true;
  });

  onMount(() => {
    // --open and --mode, as the Mac app takes them, for screenshots.
    const params = new URLSearchParams(location.search);
    ws.start().then(async () => {
      setTimeout(() => api.trace(`workspace: ${ws.files.length} files, branch=${ws.git?.branch}, changes=${ws.changes.length}, tree=${ws.children.get("")?.length}`), 1500);
      const file = params.get("open");
      if (!file) return;
      await ws.open(file.match(/^[A-Za-z]:|^\//) ? file : root + (root.includes("\\") ? "\\" : "/") + file);
      const mode = params.get("mode");
      const doc = ws.doc(ws.active);
      if (doc && (mode === "split" || mode === "preview")) doc.view = mode;
    });
    const unlisteners = [
      // This window's folder only; a global listen would hear every window's.
      getCurrentWebviewWindow().listen<string[]>("fs-changed", (e) => ws.changed(e.payload)),
      // Files dropped from Explorer on the terminal type their paths; elsewhere they open.
      getCurrentWebview().onDragDropEvent((e) => {
        if (e.payload.type !== "drop") return;
        const { x, y } = e.payload.position.toLogical(devicePixelRatio);
        const onTerminal = document.elementFromPoint(x, y)?.closest(".terminal-area");
        if (onTerminal) typePaths(e.payload.paths);
        else for (const p of e.payload.paths) api.isFolder(p).then((folder) => (folder ? api.openFolder(p) : ws.open(p)));
      }),
      listen<Settings>("settings-changed", async (e) => {
        ws.settings = e.payload;
        ws.agent = (await api.agents()).current;
      }),
      win.onCloseRequested(async (event) => {
        event.preventDefault();
        await ws.flushDrafts();
        const busy = (await Promise.all(ws.terminals.map((t) => (t.id !== null && !t.exited ? api.terminalBusy(t.id) : false)))).filter(Boolean).length;
        if (busy) {
          const answer = await ask("Close the window?", busy === 1 ? "Something is still running in a terminal, and closing the window stops it." : `Something is still running in ${busy} terminals, and closing the window stops them.`, ["Close", "Cancel"], "Close");
          if (answer !== "Close") return;
        }
        await win.destroy();
      }),
    ];
    return () => unlisteners.forEach((u) => u.then((f) => f()));
  });

  function where(): Where {
    const el = document.activeElement;
    if (el?.closest(".xterm")) return "terminal";
    if (el?.closest(".cm-editor")) return "editor";
    return "other";
  }

  async function run(command: Command) {
    const s = ws.settings;
    switch (command) {
      case "toggleFullTerminal": ws.toggleFullTerminal(); break;
      case "toggleTerminal": ws.toggleTerminal(); break;
      case "toggleSidebar": ws.sidebarShown = !ws.sidebarShown; break;
      case "toggleMargins": if (s) { s.margins = !s.margins; api.saveSettings($state.snapshot(s)); } break;
      case "filesOrChanges": ws.sidebarShown = true; ws.sidebarMode = ws.sidebarMode === "files" ? "changes" : "files"; break;
      case "goToFile": ws.goToFile = true; break;
      case "agentTab": ws.newTerminal(true); break;
      case "newTerminal": ws.newTerminal(false); break;
      case "clearTerminal": ws.currentTerminal?.clear(); break;
      case "nextTab": where() === "terminal" ? ws.cycleTerminal(1) : ws.cycleTab(1); break;
      case "previousTab": where() === "terminal" ? ws.cycleTerminal(-1) : ws.cycleTab(-1); break;
      case "cycleView": ws.cycleView(); break;
      case "moveToSide": ws.toggleSide(); break;
      case "save": ws.save(); break;
      case "closeTab": { const d = focusedDoc; if (d) ws.close(d.path); break; }
      case "closeWindow": win.close(); break;
      case "biggerText": if (s) { s.fontSize = Math.min(20, s.fontSize + 1); api.saveSettings($state.snapshot(s)); } break;
      case "smallerText": if (s) { s.fontSize = Math.max(10, s.fontSize - 1); api.saveSettings($state.snapshot(s)); } break;
      case "newWindow": api.newWindow(); break;
      case "openFolder": { const f = await pickFolder({ directory: true }); if (typeof f === "string") api.openFolder(f); break; }
      case "settings": settingsOpen = true; break;
      case "fullScreen": fullScreen = !(await win.isFullscreen()); win.setFullscreen(fullScreen); break;
      case "copy": document.execCommand("copy"); break;
      case "paste": navigator.clipboard.readText().then((t) => t && ws.currentTerminal?.paste(t)); break;
      case "undoTrash": { const back = await api.undoTrash().catch(() => null); if (back) ws.refresh(); break; }
    }
  }

  function keydown(e: KeyboardEvent) {
    // CodeMirror's own Ctrl+Z goes first in the editor; elsewhere Ctrl+Z puts back what went to the bin.
    const command = commandFor(e, where());
    if (!command) return;
    if (command === "undoTrash" && (e.target as HTMLElement)?.closest("input, textarea")) return;
    e.preventDefault();
    e.stopPropagation();
    run(command);
  }

  // Dragging the dividers.
  function dragSidebar(e: PointerEvent) {
    const start = e.clientX, width = ws.sidebarWidth;
    drag(e, (ev) => (ws.sidebarWidth = Math.max(180, Math.min(520, width + ev.clientX - start))));
  }
  function dragTerminal(e: PointerEvent) {
    const start = e.clientY, height = ws.terminalHeight;
    drag(e, (ev) => (ws.terminalHeight = Math.max(120, Math.min(innerHeight - 160, height - (ev.clientY - start)))));
  }
  function drag(e: PointerEvent, move: (e: PointerEvent) => void) {
    const target = e.currentTarget as HTMLElement;
    target.setPointerCapture(e.pointerId);
    target.onpointermove = move;
    target.onpointerup = () => (target.onpointermove = null);
  }

  /** Types paths into the terminal as a shell reads them, quoted when they have spaces. */
  function typePaths(paths: string[]) {
    if (!paths.length) return;
    const term = ws.currentTerminal;
    term?.paste(paths.map((p) => (/[\s'"&()]/.test(p) ? `"${p}"` : p)).join(" ") + " ");
    term?.focus();
  }
  // The sidebar's rows are dragged with the pointer and dropped here (see Sidebar.svelte).
  $effect(() => {
    ws.dropOnTerminal = typePaths;
  });

  function pointer(e: PointerEvent) {
    if (focusMode) barsShown = e.clientY < 56;
  }
</script>

<svelte:window onkeydowncapture={keydown} onpointermove={pointer} />

<div class="window" class:focus-mode={focusMode} class:bars-hidden={focusMode && !barsShown}>
  {#if ws.sidebarShown}
    <div class="sidebar" style="width: {ws.sidebarWidth}px">
      <Sidebar {ws} />
    </div>
    <div class="divider vertical" role="separator" onpointerdown={dragSidebar}></div>
  {/if}

  <main>
    {#if editorShown}
      <section class="content">
        <header class="bar">
          <button class="icon-button" title="Sidebar (Ctrl+B)" onclick={() => (ws.sidebarShown = !ws.sidebarShown)} aria-label="Toggle sidebar"><Icon name="sidebar" /></button>
          <div class="tabs">
            {#each ws.docs as doc (doc.path)}
              <div class="tab" class:selected={doc.path === ws.active || doc.path === ws.side} title={ws.relative(doc.path) ?? doc.path}>
                <button class="tab-name" onclick={(e) => ws.show(doc.path, e.altKey)} onauxclick={(e) => e.button === 1 && ws.close(doc.path)}>{doc.name}</button>
                <button class="tab-close" class:dirty={doc.dirty} aria-label="Close" onclick={() => ws.close(doc.path)}><span class="dot">●</span><span class="x"><Icon name="close" size={12} /></span></button>
              </div>
            {/each}
          </div>
          {#if ws.twoVideos}
            <button class="icon-button" title="Play both from the same moment" aria-label="Play both" onclick={() => ws.playBoth()}><Icon name="play" /></button>
            <button class="icon-button" title="Both back to the start" aria-label="Both back to the start" onclick={() => ws.rewindBoth()}><Icon name="rewind" /></button>
          {/if}
          {#if focusedDoc && isTeX(focusedDoc.path)}
            {#if focusedDoc.building}
              <span class="build">Building…</span>
            {:else if focusedDoc.buildLog}
              <button class="button build-failed" title="Show the errors" onclick={() => tell(`“${focusedDoc.name}” didn't build.`, focusedDoc.buildLog ?? "")}>Build failed</button>
            {/if}
          {/if}
          {#if focusedDoc && hasPreview(focusedDoc.path)}
            <div class="track">
              {#each [["source", "Source"], ["split", "Split"], ["preview", "Preview"]] as [v, title]}
                <button class="pill" class:selected={focusedDoc.view === v} onclick={() => (focusedDoc.view = v as "source")}>{title}</button>
              {/each}
            </div>
          {/if}
          <button class="icon-button" title="Move to the side / close the side (Ctrl+\)" class:active={!!ws.side} onclick={() => ws.toggleSide()} aria-label="Side by side"><Icon name="split" /></button>
          <button class="icon-button" title="Settings (Ctrl+,)" onclick={() => (settingsOpen = true)} aria-label="Settings"><Icon name="gear" /></button>
        </header>
        <div class="panes">
          {#if activeDoc}
            <div class="pane-wrap">
              {#if sideDoc}<div class="pane-title" class:focused={ws.focusedPane === "active"}>{activeDoc.name}</div>{/if}
              {#key activeDoc.path}<Pane doc={activeDoc} {ws} pane="active" />{/key}
            </div>
          {:else}
            <div class="empty">
              <p>Open a file from the sidebar, or press Ctrl+P.</p>
            </div>
          {/if}
          {#if sideDoc}
            <div class="pane-wrap side">
              <div class="pane-title" class:focused={ws.focusedPane === "side"}>{sideDoc.name}</div>
              {#key sideDoc.path}<Pane doc={sideDoc} {ws} pane="side" />{/key}
            </div>
          {/if}
        </div>
      </section>
    {/if}

    {#if ws.terminalShown && ws.terminals.length}
      {#if editorShown}<div class="divider horizontal" role="separator" onpointerdown={dragTerminal}></div>{/if}
      <section class="terminal-area" style={editorShown ? `height: ${ws.terminalHeight}px` : "flex: 1"} aria-label="Terminal">
        <header class="bar terminal-bar" role="toolbar" tabindex="-1" ondblclick={(e) => e.target === e.currentTarget && ws.toggleFullTerminal()}>
          {#if !editorShown && !ws.sidebarShown}
            <button class="icon-button" title="Sidebar (Ctrl+B)" onclick={() => (ws.sidebarShown = true)} aria-label="Show sidebar"><Icon name="sidebar" /></button>
          {/if}
          <div class="track terminal-tabs">
            {#each ws.terminals as t (t.key)}
              <span class="pill" class:selected={t.key === ws.activeTerminal}>
                <button class="term-name" onclick={() => { ws.activeTerminal = t.key; t.focus(); }}>{t.title}</button>
                <button class="term-close" aria-label="Close terminal" onclick={() => ws.closeTerminal(t)}><Icon name="close" size={10} /></button>
              </span>
            {/each}
          </div>
          <button class="icon-button" title="New terminal (Ctrl+Shift+T)" onclick={() => ws.newTerminal(false)} aria-label="New terminal"><Icon name="plus" /></button>
          {#if ws.agent}
            <button class="button agent" title="Start {ws.agent.name} in a new tab (Ctrl+Shift+A)" onclick={() => ws.newTerminal(true)}>{ws.agent.name}</button>
          {/if}
          <span class="spacer"></span>
          <button class="icon-button" class:active={!!ws.settings?.spotlight} title="Focus mode" aria-label="Focus mode" onclick={() => { if (ws.settings) { ws.settings.spotlight = !ws.settings.spotlight; api.saveSettings($state.snapshot(ws.settings)); } }}><Icon name="bulb" /></button>
          <button class="icon-button" class:active={ws.terminalFull} title="Fill the window (Ctrl+Shift+J)" aria-label="Fill the window" onclick={() => ws.toggleFullTerminal()}><Icon name={ws.terminalFull ? "collapse" : "expand"} /></button>
          {#if !editorShown}
            <button class="icon-button" title="Settings (Ctrl+,)" onclick={() => (settingsOpen = true)} aria-label="Settings"><Icon name="gear" /></button>
          {/if}
        </header>
        <div class="terminals">
          {#each ws.terminals as t (t.key)}
            <Terminal term={t} {ws} visible={t.key === ws.activeTerminal} />
          {/each}
        </div>
      </section>
    {/if}
  </main>
</div>

{#if settingsOpen && ws.settings}
  <SettingsSheet bind:settings={ws.settings} onclose={() => (settingsOpen = false)} />
{/if}

<style>
  .window { display: flex; height: 100%; }
  .sidebar { flex: none; height: 100%; overflow: hidden; }
  main { flex: 1; min-width: 0; display: flex; flex-direction: column; }
  .content { flex: 1; min-height: 120px; display: flex; flex-direction: column; }
  .bar { height: var(--bar); flex: none; display: flex; align-items: center; gap: 6px; padding: 0 8px; border-bottom: 1px solid var(--border); transition: opacity 0.3s; }
  .terminal-bar { height: var(--terminal-bar); border-bottom: 0; }
  .bars-hidden .bar, .bars-hidden :global(.sidebar) { opacity: 0; }
  .tabs { flex: 1; min-width: 0; display: flex; gap: 2px; overflow-x: auto; scrollbar-width: none; }
  .tab { display: flex; align-items: center; border-radius: var(--small-radius); color: var(--secondary); flex: none; }
  .tab:hover { background: var(--hover); }
  .tab.selected { background: var(--plate); color: var(--text); }
  .tab-name { border: 0; background: transparent; padding: 5px 4px 5px 10px; cursor: default; max-width: 220px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .tab-close { border: 0; background: transparent; width: 22px; height: 22px; margin-right: 4px; border-radius: 4px; color: var(--tertiary); font-size: 10px; cursor: default; }
  .tab-close:hover { background: var(--plate); color: var(--text); }
  .tab-close .dot { display: none; }
  .tab-close.dirty .dot { display: inline; }
  .tab-close.dirty .x { display: none; }
  .tab-close.dirty:hover .dot { display: none; }
  .tab-close.dirty:hover .x { display: inline; }
  .panes { flex: 1; min-height: 0; display: flex; }
  .pane-wrap { flex: 1; min-width: 0; display: flex; flex-direction: column; }
  .pane-wrap.side { border-left: 1px solid var(--border); }
  .pane-title { padding: 4px 12px; font-size: 12px; color: var(--tertiary); border-bottom: 1px solid var(--border); }
  .pane-title.focused { color: var(--text); }
  .empty { flex: 1; display: flex; align-items: center; justify-content: center; color: var(--tertiary); }
  .divider { flex: none; background: var(--border); }
  .divider.vertical { width: 1px; cursor: col-resize; position: relative; }
  .divider.horizontal { height: 1px; cursor: row-resize; position: relative; }
  .divider::after { content: ""; position: absolute; inset: -3px; }
  .terminal-area { display: flex; flex-direction: column; min-height: 0; }
  .terminal-tabs { min-width: 0; overflow-x: auto; scrollbar-width: none; }
  .terminal-tabs .pill { padding: 0 4px 0 0; }
  .term-name { border: 0; background: transparent; padding: 3px 4px 3px 10px; cursor: default; color: inherit; }
  .term-close { border: 0; background: transparent; width: 18px; height: 18px; border-radius: 50%; font-size: 9px; color: var(--tertiary); cursor: default; visibility: hidden; }
  .pill:hover .term-close, .pill.selected .term-close { visibility: visible; }
  .term-close:hover { background: var(--plate); color: var(--text); }
  .agent { padding: 3px 10px; }
  .build { color: var(--tertiary); font-size: 12px; }
  .build-failed { color: var(--deleted); border-color: color-mix(in srgb, var(--deleted) 40%, var(--border)); padding: 3px 10px; }
  .spacer { flex: 1; }
  .terminals { flex: 1; min-height: 0; position: relative; }
</style>
