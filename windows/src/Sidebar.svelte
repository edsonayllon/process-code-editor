<script lang="ts">
  // The file tree with git status, the Changes list, and go-to-file. The Mac app's SidebarView.
  import { api, join, relativeTo, type GitState } from "./api";
  import { ask, tell } from "./questions.svelte";
  import Icon from "./Icon.svelte";
  import type { Workspace } from "./workspace.svelte";

  let { ws }: { ws: Workspace } = $props();

  let query = $state("");
  let filter: HTMLInputElement | undefined = $state();
  let picked = $state(0);
  let menu = $state<{ x: number; y: number; rel: string; isDir: boolean } | null>(null);

  const letters: Record<GitState, string> = { modified: "M", added: "A", untracked: "U", deleted: "D", renamed: "R", conflicted: "!", ignored: "" };

  interface Row { rel: string; name: string; isDir: boolean; depth: number }

  const rows = $derived.by(() => {
    const out: Row[] = [];
    const walk = (dir: string, depth: number) => {
      for (const [name, isDir] of ws.children.get(dir) ?? []) {
        const rel = dir ? `${dir}/${name}` : name;
        out.push({ rel, name, isDir, depth });
        if (isDir && ws.expanded.has(rel)) walk(rel, depth + 1);
      }
    };
    walk("", 0);
    return out;
  });

  /** Go to file: every character of the query in order, best when they're together and in the name. */
  function score(path: string, q: string): number {
    const p = path.toLowerCase();
    let at = -1, total = 0, run = 0;
    for (const ch of q) {
      const next = p.indexOf(ch, at + 1);
      if (next < 0) return -1;
      run = next === at + 1 ? run + 1 : 0;
      total += 1 + run * 2;
      at = next;
    }
    const name = p.slice(p.lastIndexOf("/") + 1);
    if (name.includes(q)) total += 20;
    if (name.startsWith(q)) total += 10;
    return total - p.length * 0.01;
  }

  const matches = $derived.by(() => {
    const q = query.trim().toLowerCase().replace(/\\/g, "/");
    if (!q) return [];
    return ws.files
      .map((f) => [f, score(f, q)] as const)
      .filter(([, s]) => s >= 0)
      .sort((a, b) => b[1] - a[1])
      .slice(0, 60)
      .map(([f]) => f);
  });

  $effect(() => {
    if (ws.goToFile) {
      ws.sidebarShown = true;
      queueMicrotask(() => filter?.focus());
    }
  });
  $effect(() => {
    void query;
    picked = 0;
  });

  function openRow(row: Row, e?: MouseEvent) {
    ws.selectedRow = row.rel;
    if (row.isDir) ws.toggleFolder(row.rel);
    else ws.open(join(ws.root, row.rel), !!e?.altKey);
  }

  function filterKey(e: KeyboardEvent) {
    if (e.key === "ArrowDown") { picked = Math.min(picked + 1, matches.length - 1); e.preventDefault(); }
    else if (e.key === "ArrowUp") { picked = Math.max(picked - 1, 0); e.preventDefault(); }
    else if (e.key === "Enter" && matches[picked]) {
      ws.open(join(ws.root, matches[picked]), e.altKey);
      query = "";
      ws.goToFile = false;
      filter?.blur();
    } else if (e.key === "Escape") {
      query = "";
      ws.goToFile = false;
      filter?.blur();
    }
  }

  function contextMenu(e: MouseEvent, rel: string, isDir: boolean) {
    e.preventDefault();
    ws.selectedRow = rel;
    menu = { x: Math.min(e.clientX, innerWidth - 220), y: Math.min(e.clientY, innerHeight - 240), rel, isDir };
  }

  async function act(action: string) {
    if (!menu) return;
    const { rel, isDir } = menu;
    const path = join(ws.root, rel);
    menu = null;
    switch (action) {
      case "open": ws.open(path); break;
      case "side": ws.open(path, true); break;
      case "type": ws.currentTerminal?.paste(quoted(path) + " "); ws.currentTerminal?.focus(); break;
      case "copy": navigator.clipboard.writeText(path); break;
      case "copyRelative": navigator.clipboard.writeText(rel); break;
      case "reveal": api.reveal(path); break;
      case "trash": trash(path, rel, isDir); break;
    }
  }

  /** A path as a shell reads it: quoted when it has spaces. */
  function quoted(path: string) {
    return /[\s'"&()]/.test(path) ? `"${path}"` : path;
  }

  /** Moves to the Recycle Bin, asking first only when that would lose something git doesn't have. */
  async function trash(path: string, rel: string, isDir: boolean) {
    const warnings = await api.trashWarnings(path);
    const inside = (p: string) => relativeTo(path, p) !== undefined;
    const unsaved = ws.docs.filter((d) => d.dirty && inside(d.path));
    if (unsaved.length) warnings.push(unsaved.length === 1 ? `“${unsaved[0].name}” has unsaved changes. They'll be lost.` : `${unsaved.length} files in it have unsaved changes. They'll be lost.`);
    if (warnings.length) {
      const answer = await ask(`Move “${rel.split("/").pop()}” to the Recycle Bin?`, warnings.join("\n\n") + "\n\nYou can restore it from the Recycle Bin.", ["Move to Recycle Bin", "Cancel"], "Move to Recycle Bin");
      if (answer !== "Move to Recycle Bin") return;
    }
    for (const d of unsaved) {
      d.saved = d.text;
      await ws.close(d.path);
    }
    for (const d of ws.docs.filter((d) => inside(d.path))) await ws.close(d.path);
    try {
      await api.trash(path);
    } catch (e) {
      await tell("It couldn't be moved to the Recycle Bin.", String(e));
    }
    if (isDir) ws.expanded.delete(rel);
    ws.refresh();
  }

  /**
   * Dragging a row onto the terminal types its path. Done with the pointer rather than HTML drag
   * and drop, which WebView2 turns off while the window takes files from Explorer.
   */
  let suppressClick = false;
  function pointerDown(e: PointerEvent, rel: string, name: string) {
    if (e.button !== 0) return;
    const start = { x: e.clientX, y: e.clientY };
    const target = e.currentTarget as HTMLElement;
    const move = (ev: PointerEvent) => {
      if (!ws.dragging && Math.hypot(ev.clientX - start.x, ev.clientY - start.y) < 6) return;
      if (!ws.dragging) target.setPointerCapture(ev.pointerId);
      ws.dragging = { name, x: ev.clientX, y: ev.clientY };
    };
    const up = (ev: PointerEvent) => {
      target.removeEventListener("pointermove", move);
      target.removeEventListener("pointerup", up);
      if (!ws.dragging) return;
      ws.dragging = null;
      suppressClick = true;
      setTimeout(() => (suppressClick = false));
      if (document.elementFromPoint(ev.clientX, ev.clientY)?.closest(".terminal-area")) ws.dropOnTerminal([join(ws.root, rel)]);
    };
    target.addEventListener("pointermove", move);
    target.addEventListener("pointerup", up);
  }
</script>

<svelte:window onclick={() => (menu = null)} onkeydown={(e) => e.key === "Escape" && (menu = null)} />

<aside class="sidebar">
  <div class="top">
    <div class="track">
      <button class="pill" class:selected={ws.sidebarMode === "files"} onclick={() => (ws.sidebarMode = "files")}>Files</button>
      <button class="pill" class:selected={ws.sidebarMode === "changes"} onclick={() => (ws.sidebarMode = "changes")}>
        Changes {#if ws.changes.length}<span class="count">{ws.changes.length}</span>{/if}
      </button>
    </div>
  </div>
  <div class="filter">
    <input bind:this={filter} bind:value={query} onkeydown={filterKey} onfocus={() => (ws.focus = "other")} onblur={() => (ws.goToFile = false)} placeholder="Go to file  (Ctrl+P)" spellcheck="false" />
  </div>

  <div class="list" role="tree">
    {#if query.trim()}
      {#each matches as f, i (f)}
        <button class="row" class:selected={i === picked} onclick={(e) => { ws.open(join(ws.root, f), e.altKey); query = ""; }} onmouseenter={() => (picked = i)}>
          <span class="name">{f.split("/").pop()}</span>
          <span class="dim">{f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : ""}</span>
        </button>
      {:else}
        <p class="empty">No file matches.</p>
      {/each}
    {:else if ws.sidebarMode === "files"}
      {#each rows as row (row.rel)}
        {@const state = ws.stateOf(row.rel, row.isDir)}
        <button
          class="row git-{state}"
          class:selected={ws.selectedRow === row.rel || (!row.isDir && ws.relative(ws.active ?? "") === row.rel)}
          style="padding-left: {12 + row.depth * 14}px"
          onpointerdown={(e) => pointerDown(e, row.rel, row.name)}
          onclick={(e) => !suppressClick && openRow(row, e)}
          oncontextmenu={(e) => contextMenu(e, row.rel, row.isDir)}
          title={row.rel}
        >
          <span class="chevron">{#if row.isDir}<Icon name={ws.expanded.has(row.rel) ? "down" : "right"} size={12} />{/if}</span>
          <span class="name" class:dir={row.isDir}>{row.name}</span>
          {#if state && !row.isDir}<span class="letter">{letters[state]}</span>{/if}
        </button>
      {/each}
    {:else}
      {#if ws.git && !ws.git.isRepository}
        <p class="empty">This folder isn't a git repository.</p>
      {:else if !ws.gitAnswered}
        <p class="empty">Git didn't answer in time.</p>
      {/if}
      {#each ws.changes as [rel, state] (rel)}
        {@const clean = rel.replace(/\/$/, "")}
        <button class="row git-{state}" class:selected={ws.relative(ws.active ?? "") === clean} onclick={(e) => !rel.endsWith("/") && ws.open(join(ws.root, clean), e.altKey)} oncontextmenu={(e) => contextMenu(e, clean, rel.endsWith("/"))} title={clean}>
          <span class="name">{clean.split("/").pop()}</span>
          <span class="dim">{clean.includes("/") ? clean.slice(0, clean.lastIndexOf("/")) : ""}</span>
          <span class="letter">{letters[state]}</span>
        </button>
      {:else}
        {#if ws.git?.isRepository}<p class="empty">No changes.</p>{/if}
      {/each}
    {/if}
  </div>

  {#if ws.git?.branch}
    <div class="branch" title="Branch">
      <span class="b"><Icon name="branch" size={13} /> {ws.git.branch}</span>
      {#if ws.git.ahead}<span>↑{ws.git.ahead}</span>{/if}
      {#if ws.git.behind}<span>↓{ws.git.behind}</span>{/if}
    </div>
  {/if}
</aside>

{#if ws.dragging}
  <div class="drag-label" style="left: {ws.dragging.x + 12}px; top: {ws.dragging.y + 8}px">{ws.dragging.name}</div>
{/if}

{#if menu}
  <div class="menu" style="left: {menu.x}px; top: {menu.y}px" role="menu">
    {#if !menu.isDir}
      <button onclick={() => act("open")}>Open</button>
      <button onclick={() => act("side")}>Open to the Side</button>
      <hr />
    {/if}
    <button onclick={() => act("type")}>Type Path in Terminal</button>
    <button onclick={() => act("copy")}>Copy Path</button>
    <button onclick={() => act("copyRelative")}>Copy Relative Path</button>
    <button onclick={() => act("reveal")}>Show in Explorer</button>
    <hr />
    <button onclick={() => act("trash")}>Move to Recycle Bin</button>
  </div>
{/if}

<style>
  .sidebar { height: 100%; display: flex; flex-direction: column; background: var(--sidebar); }
  .top { height: var(--bar); display: flex; align-items: center; padding: 0 12px; }
  .count { color: var(--tertiary); font-size: 11px; }
  .filter { padding: 0 10px 8px; }
  .filter input { width: 100%; background: var(--bg); }
  .list { flex: 1; overflow: auto; padding-bottom: 8px; }
  .row { display: flex; align-items: center; gap: 6px; width: 100%; height: var(--row); padding: 0 10px 0 12px; border: 0; background: transparent; text-align: left; cursor: default; white-space: nowrap; color: var(--text); }
  .row:hover { background: var(--hover); }
  .row.selected { background: var(--plate); }
  .row.git-modified .name, .row.git-renamed .name { color: var(--modified); }
  .row.git-added .name, .row.git-untracked .name { color: var(--added); }
  .row.git-deleted .name, .row.git-conflicted .name { color: var(--deleted); }
  .row.git-ignored .name { color: var(--tertiary); }
  .chevron { width: 12px; color: var(--tertiary); flex: none; display: inline-flex; }
  .b { display: inline-flex; align-items: center; gap: 4px; }
  .name { overflow: hidden; text-overflow: ellipsis; }
  .dim { color: var(--tertiary); font-size: 11px; overflow: hidden; text-overflow: ellipsis; flex: 1; }
  .letter { margin-left: auto; font-size: 11px; font-weight: 600; }
  .row.git-modified .letter, .row.git-renamed .letter { color: var(--modified); }
  .row.git-added .letter, .row.git-untracked .letter { color: var(--added); }
  .row.git-deleted .letter, .row.git-conflicted .letter { color: var(--deleted); }
  .empty { color: var(--tertiary); padding: 8px 14px; margin: 0; }
  .branch { display: flex; gap: 8px; padding: 8px 14px; color: var(--secondary); border-top: 1px solid var(--border); font-size: 12px; }
  .drag-label { position: fixed; z-index: 60; pointer-events: none; padding: 3px 8px; border-radius: var(--small-radius); background: var(--bg); border: 1px solid var(--border); box-shadow: 0 4px 12px rgba(0,0,0,0.18); }
  .menu { position: fixed; z-index: 50; min-width: 200px; background: var(--bg); border: 1px solid var(--border); border-radius: var(--radius); padding: 4px; box-shadow: 0 8px 24px rgba(0,0,0,0.2); }
  .menu button { display: block; width: 100%; text-align: left; border: 0; background: transparent; padding: 6px 10px; border-radius: var(--small-radius); cursor: default; }
  .menu button:hover { background: var(--selection); }
  .menu hr { border: 0; height: 1px; background: var(--border); margin: 4px 0; }
</style>
