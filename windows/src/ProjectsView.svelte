<script lang="ts">
  // A new window lists the git repositories in the projects folder, most recently worked on first.
  // The Mac app's ProjectsView.
  import { onMount } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
  import { open as pickFolder } from "@tauri-apps/plugin-dialog";
  import { api, type GitHubState, type Project, type RemoteRepo, type Settings } from "./api";
  import { ask, tell } from "./questions.svelte";
  import { commandFor } from "./keymap";
  import Icon from "./Icon.svelte";
  import SettingsSheet from "./SettingsSheet.svelte";
  import { applyAppearance } from "./theme";

  let projects = $state<Project[]>([]);
  let loading = $state(true);
  let search = $state("");
  let selected = $state<string | null>(null);
  let privacy = $state<Record<string, boolean>>(loadPrivacy());
  let github = $state<GitHubState>("ready");
  let setup = $state<string | null>(null);
  let signInCode = $state<string | null>(null);
  let settings = $state<Settings | null>(null);
  let settingsOpen = $state(false);
  let menu = $state<{ x: number; y: number; project: Project } | null>(null);
  let sheet = $state<"clone" | "new" | null>(null);
  let cloneSource = $state("");
  let repos = $state<RemoteRepo[]>([]);
  let newName = $state("");
  let newPublish = $state<"private" | "public" | "">("private");
  let busy = $state<string | null>(null);
  let field: HTMLInputElement | undefined = $state();

  const activity = (p: Project) => Math.max(p.lastOpened ?? 0, p.lastCommit ?? 0);

  function loadPrivacy(): Record<string, boolean> {
    try {
      return JSON.parse(localStorage.getItem("privacy") ?? "{}");
    } catch {
      return {};
    }
  }

  const visible = $derived(
    projects
      .filter((p) => !search.trim() || p.name.toLowerCase().includes(search.trim().toLowerCase()))
      // When it was last worked on: opened here or committed to, whichever is later.
      .sort((a, b) => activity(b) - activity(a)),
  );

  $effect(() => {
    if (!visible.some((p) => p.path === selected)) selected = visible[0]?.path ?? null;
  });
  $effect(() => applyAppearance(settings?.appearance));

  async function load() {
    loading = true;
    projects = await api.projects();
    loading = false;
    // The list shows first and asks GitHub afterwards, so the locks never hold it up.
    const slugs = projects.map((p) => p.slug).filter((s): s is string => !!s);
    api.privacy(slugs).then((found) => {
      privacy = { ...privacy, ...found };
      try {
        localStorage.setItem("privacy", JSON.stringify(privacy));
      } catch {}
    });
    checkGitHub();
  }

  async function checkGitHub() {
    github = await api.githubState();
  }

  onMount(() => {
    api.settings().then((s) => (settings = s));
    load();
    field?.focus();
    const u = [
      // A window opened or closed somewhere: the green dots follow.
      listen("windows-changed", async () => {
        const open = (await api.openFolders()).map((p) => p.toLowerCase());
        for (const p of projects) p.isOpen = open.includes(p.path.toLowerCase());
      }),
      listen<Settings>("settings-changed", (e) => {
        const moved = settings && settings.projectsFolder !== e.payload.projectsFolder;
        settings = e.payload;
        if (moved) load();
      }),
      getCurrentWebviewWindow().listen<string>("github-code", (e) => {
        signInCode = e.payload;
        navigator.clipboard.writeText(e.payload).catch(() => {});
      }),
      getCurrentWebviewWindow().listen<{ ok: boolean; message: string }>("github-done", (e) => {
        signInCode = null;
        setup = e.payload.ok ? null : e.payload.message;
        checkGitHub();
        if (e.payload.ok) load();
      }),
    ];
    return () => u.forEach((p) => p.then((f) => f()));
  });

  function open(p: Project | undefined) {
    if (p) api.openFolder(p.path);
  }

  function keydown(e: KeyboardEvent) {
    if (sheet || settingsOpen) return;
    const command = commandFor(e, "other");
    if (command === "settings") { e.preventDefault(); settingsOpen = true; return; }
    if (command === "newWindow") { e.preventDefault(); api.newWindow(); return; }
    if (command === "openFolder") { e.preventDefault(); openOther(); return; }
    if (command === "undoTrash" && !(e.target as HTMLElement).closest("input")) { e.preventDefault(); api.undoTrash().then((p) => { if (p) load(); }); return; }
    const i = visible.findIndex((p) => p.path === selected);
    if (e.key === "ArrowDown") { selected = visible[Math.min(i + 1, visible.length - 1)]?.path ?? selected; e.preventDefault(); }
    if (e.key === "ArrowUp") { selected = visible[Math.max(i - 1, 0)]?.path ?? selected; e.preventDefault(); }
    if (e.key === "Enter") open(visible[i]);
  }

  async function openOther() {
    const folder = await pickFolder({ directory: true, title: "Open Folder" });
    if (typeof folder === "string") api.openFolder(folder);
  }

  function age(seconds: number | null): string {
    if (!seconds) return "";
    const s = Math.max(Date.now() / 1000 - seconds, 0);
    if (s < 60) return "now";
    if (s < 3600) return `${Math.floor(s / 60)}m`;
    if (s < 86400) return `${Math.floor(s / 3600)}h`;
    if (s < 86400 * 14) return `${Math.floor(s / 86400)}d`;
    if (s < 86400 * 61) return `${Math.floor(s / (86400 * 7))}w`;
    if (s < 86400 * 365) return `${Math.floor(s / (86400 * 30.44))}mo`;
    return `${Math.floor(s / (86400 * 365.25))}y`;
  }

  function contextMenu(e: MouseEvent, project: Project) {
    e.preventDefault();
    selected = project.path;
    menu = { x: Math.min(e.clientX, innerWidth - 220), y: Math.min(e.clientY, innerHeight - 200), project };
  }

  async function act(action: string) {
    const p = menu?.project;
    menu = null;
    if (!p) return;
    if (action === "open") open(p);
    if (action === "reveal") api.reveal(p.path);
    if (action === "web" && p.webUrl) api.openUrl(p.webUrl);
    if (action === "forget") { await api.forgetProject(p.path); load(); }
    if (action === "publish") publish(p);
    if (action === "trash") trash(p);
  }

  async function publish(p: Project) {
    const answer = await ask(`Publish “${p.name}” to GitHub?`, "GitHub makes the repository, it becomes origin, and the commits are pushed.", ["Publish Private", "Publish Public", "Cancel"]);
    if (answer !== "Publish Private" && answer !== "Publish Public") return;
    busy = `Publishing ${p.name}…`;
    try {
      const url = await api.publish(p.path, answer === "Publish Private");
      busy = null;
      await tell(`“${p.name}” is on GitHub.`, url);
      load();
    } catch (e) {
      busy = null;
      await tell("It couldn't be published.", String(e));
      checkGitHub();
    }
  }

  async function trash(p: Project) {
    busy = `Checking ${p.name}…`;
    const warnings = await api.projectTrashWarnings(p.path);
    busy = null;
    const answer = await ask(`Move “${p.name}” to the Recycle Bin?`, warnings.join("\n\n"), ["Move to Recycle Bin", "Cancel"], "Move to Recycle Bin");
    if (answer !== "Move to Recycle Bin") return;
    try {
      await api.trashProject(p.path);
      projects = projects.filter((x) => x.path !== p.path);
    } catch (e) {
      await tell("It couldn't be moved to the Recycle Bin.", String(e));
    }
  }

  async function startClone() {
    sheet = "clone";
    cloneSource = "";
    repos = [];
    api.githubRepos().then((r) => (repos = r.filter((x) => !projects.some((p) => p.slug === x.nameWithOwner.toLowerCase())))).catch(() => {});
  }

  async function clone(source = cloneSource) {
    if (!source.trim()) return;
    sheet = null;
    busy = `Cloning ${source}…`;
    try {
      const path = await api.clone(source, "");
      busy = null;
      api.openFolder(path);
      load();
    } catch (e) {
      busy = null;
      await tell("It couldn't be cloned.", String(e));
      checkGitHub();
    }
  }

  async function create() {
    if (!newName.trim()) return;
    sheet = null;
    busy = `Making ${newName}…`;
    try {
      const path = await api.createRepo(newName.trim(), newPublish || null);
      busy = null;
      api.openFolder(path);
      load();
    } catch (e) {
      busy = null;
      await tell("The repository couldn't be made.", String(e));
      load();
    }
  }

  async function installGh() {
    setup = "Installing the GitHub CLI with winget…";
    try {
      await api.githubInstall();
      setup = null;
    } catch (e) {
      setup = String(e);
    }
    checkGitHub();
  }

  async function signIn() {
    setup = "Starting the sign-in…";
    try {
      await api.githubSignIn();
      setup = null;
    } catch (e) {
      setup = String(e);
    }
  }

  async function closeLine() {
    if (!settings) return;
    settings.githubLineClosed = true;
    await api.saveSettings($state.snapshot(settings));
  }
</script>

<svelte:window onkeydown={keydown} onclick={() => (menu = null)} />

<div class="projects">
  <header>
    <input bind:this={field} class="search" bind:value={search} placeholder="Filter projects" spellcheck="false" />
    <button class="button" onclick={startClone}>Clone…</button>
    <button class="button" onclick={() => { sheet = "new"; newName = ""; }}>New Repo…</button>
    <button class="button" onclick={openOther}>Open Folder…</button>
    <button class="icon-button" title="Settings (Ctrl+,)" aria-label="Settings" onclick={() => (settingsOpen = true)}><Icon name="gear" /></button>
  </header>

  <div class="list" role="listbox" aria-label="Projects">
    {#each visible as p (p.path)}
      <button class="row" class:selected={p.path === selected} role="option" aria-selected={p.path === selected} onclick={() => (selected = p.path)} ondblclick={() => open(p)} oncontextmenu={(e) => contextMenu(e, p)}>
        <span class="dot" class:on={p.isOpen} title={p.isOpen ? "Open in a window" : undefined}></span>
        <span class="name">{p.name}</span>
        {#if p.slug && privacy[p.slug]}<span class="lock" title="Private on GitHub"><Icon name="lock" size={12} /></span>{/if}
        {#if p.branch && p.branch !== "main" && p.branch !== "master"}<span class="branch">{p.branch}</span>{/if}
        {#if p.isRepository && !p.remote}<span class="dim">not on GitHub</span>{/if}
        {#if !p.isRepository}<span class="dim">folder</span>{/if}
        <span class="spacer"></span>
        {#if p.changes}<span class="changes" title="Uncommitted changes">{p.changes}</span>{/if}
        {#if p.ahead}<span class="dim" title="Commits to push">↑{p.ahead}</span>{/if}
        {#if p.behind}<span class="dim" title="Commits to pull">↓{p.behind}</span>{/if}
        <span class="age">{age(activity(p) || null)}</span>
      </button>
    {:else}
      <p class="empty">{loading ? "Reading the projects folder…" : search ? "No project matches." : "No git repositories in the projects folder yet. Clone one or start a new one."}</p>
    {/each}
  </div>

  {#if busy}<div class="status">{busy}</div>{/if}

  {#if (github === "notInstalled" || github === "signedOut") && !settings?.githubLineClosed}
    <footer class="github">
      {#if signInCode}
        <span>Enter <strong>{signInCode}</strong> on GitHub's page (it's on the clipboard).</span>
      {:else if setup}
        <span>{setup}</span>
      {:else if github === "notInstalled"}
        <span>Cloning, publishing and the locks use the GitHub CLI, which isn't installed.</span>
        <button class="button primary" onclick={installGh}>Install GitHub CLI</button>
      {:else}
        <span>Cloning, publishing and the locks use the GitHub CLI, which isn't signed in.</span>
        <button class="button primary" onclick={signIn}>Sign In to GitHub</button>
      {/if}
      <button class="icon-button" aria-label="Close" onclick={closeLine}><Icon name="close" size={14} /></button>
    </footer>
  {/if}
</div>

{#if menu}
  <div class="menu" style="left: {menu.x}px; top: {menu.y}px" role="menu">
    <button onclick={() => act("open")}>Open</button>
    <button onclick={() => act("reveal")}>Show in Explorer</button>
    {#if menu.project.webUrl}<button onclick={() => act("web")}>Open on GitHub</button>{/if}
    {#if menu.project.isRepository && !menu.project.remote}<button onclick={() => act("publish")}>Publish to GitHub…</button>{/if}
    {#if menu.project.isExternal}<button onclick={() => act("forget")}>Remove from List</button>{/if}
    {#if menu.project.isRepository}<hr /><button onclick={() => act("trash")}>Move to Recycle Bin…</button>{/if}
  </div>
{/if}

{#if sheet}
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="scrim" onclick={(e) => e.target === e.currentTarget && (sheet = null)} onkeydown={(e) => e.key === "Escape" && (sheet = null)}>
    <div class="sheet" role="dialog">
      {#if sheet === "clone"}
        <h2>Clone a repository</h2>
        <!-- svelte-ignore a11y_autofocus -->
        <input autofocus bind:value={cloneSource} placeholder="owner/name or a git URL" spellcheck="false" onkeydown={(e) => e.key === "Enter" && clone()} />
        {#if repos.length}
          <div class="repos">
            {#each repos.filter((r) => !cloneSource || r.nameWithOwner.toLowerCase().includes(cloneSource.toLowerCase())) as r (r.nameWithOwner)}
              <button class="row" onclick={() => clone(r.nameWithOwner)}>{r.nameWithOwner}{#if r.isPrivate}<span class="lock"><Icon name="lock" size={12} /></span>{/if}</button>
            {/each}
          </div>
        {/if}
        <div class="buttons"><button class="button" onclick={() => (sheet = null)}>Cancel</button><button class="button primary" onclick={() => clone()} disabled={!cloneSource.trim()}>Clone</button></div>
      {:else}
        <h2>New repository</h2>
        <!-- svelte-ignore a11y_autofocus -->
        <input autofocus bind:value={newName} placeholder="Name" spellcheck="false" onkeydown={(e) => e.key === "Enter" && create()} />
        <label class="radio"><input type="radio" bind:group={newPublish} value="private" /> Publish to GitHub, private</label>
        <label class="radio"><input type="radio" bind:group={newPublish} value="public" /> Publish to GitHub, public</label>
        <label class="radio"><input type="radio" bind:group={newPublish} value="" /> Only on this PC</label>
        <div class="buttons"><button class="button" onclick={() => (sheet = null)}>Cancel</button><button class="button primary" onclick={create} disabled={!newName.trim()}>Create</button></div>
      {/if}
    </div>
  </div>
{/if}

{#if settingsOpen && settings}
  <SettingsSheet bind:settings onclose={() => (settingsOpen = false)} />
{/if}

<style>
  .projects { height: 100%; display: flex; flex-direction: column; background: var(--sidebar); }
  header { display: flex; gap: 8px; align-items: center; padding: 12px; }
  .search { flex: 1; min-width: 0; }
  .list { flex: 1; overflow: auto; padding: 0 8px 8px; }
  .row { display: flex; align-items: center; gap: 8px; width: 100%; padding: 8px 10px; border: 0; background: transparent; border-radius: var(--small-radius); text-align: left; cursor: default; color: var(--text); }
  .row:hover { background: var(--hover); }
  .row.selected { background: var(--plate); }
  .name { font-weight: 500; }
  .dot { width: 7px; height: 7px; border-radius: 50%; flex: none; }
  .dot.on { background: var(--added); }
  .branch { color: var(--accent); font-size: 12px; }
  .dim, .age { color: var(--tertiary); font-size: 12px; }
  .age { min-width: 28px; text-align: right; }
  .changes { color: var(--modified); font-size: 12px; font-weight: 600; }
  .lock { color: var(--tertiary); display: inline-flex; }
  .spacer { flex: 1; }
  .empty { color: var(--tertiary); padding: 24px; text-align: center; }
  .status { padding: 8px 16px; color: var(--secondary); border-top: 1px solid var(--border); }
  .github { display: flex; align-items: center; gap: 10px; padding: 10px 12px; border-top: 1px solid var(--border); background: var(--bg); }
  .github span { flex: 1; color: var(--secondary); }
  .menu { position: fixed; z-index: 50; min-width: 200px; background: var(--bg); border: 1px solid var(--border); border-radius: var(--radius); padding: 4px; box-shadow: 0 8px 24px rgba(0,0,0,0.2); }
  .menu button { display: block; width: 100%; text-align: left; border: 0; background: transparent; padding: 6px 10px; border-radius: var(--small-radius); cursor: default; }
  .menu button:hover { background: var(--selection); }
  .menu hr { border: 0; height: 1px; background: var(--border); margin: 4px 0; }
  .scrim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.28); display: flex; align-items: flex-start; justify-content: center; padding-top: 10vh; z-index: 80; }
  .sheet { width: min(480px, calc(100vw - 32px)); background: var(--bg); border: 1px solid var(--border); border-radius: 12px; padding: 20px; box-shadow: 0 16px 48px rgba(0, 0, 0, 0.28); }
  .sheet h2 { margin: 0 0 12px; font-size: 15px; }
  .sheet > input { width: 100%; margin-bottom: 10px; }
  .repos { max-height: 260px; overflow: auto; border: 1px solid var(--border); border-radius: var(--small-radius); margin-bottom: 10px; }
  .repos .row { border-radius: 0; padding: 6px 10px; }
  .radio { display: flex; gap: 8px; align-items: center; margin: 6px 0; }
  .buttons { display: flex; justify-content: flex-end; gap: 8px; margin-top: 12px; }
</style>
