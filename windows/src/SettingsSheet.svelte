<script lang="ts">
  // Settings are deliberately few: appearance, the code font and its size, which agent starts, the
  // shell, and the projects folder. The Mac app's SettingsView.
  import { open as pickFolder } from "@tauri-apps/plugin-dialog";
  import { api, type Agent, type Settings } from "./api";
  import { ask, tell } from "./questions.svelte";

  let { settings = $bindable(), onclose }: { settings: Settings; onclose: () => void } = $props();

  let presets = $state<Agent[]>([]);
  api.agents().then((a) => (presets = a.presets));

  const fonts = ["", "Cascadia Code", "Consolas", "JetBrains Mono", "Fira Code", "Source Code Pro", "IBM Plex Mono"];
  const shells = [
    ["", "PowerShell (pwsh if installed)"],
    ["powershell", "Windows PowerShell"],
    ["cmd", "Command Prompt"],
    ["C:\\Program Files\\Git\\bin\\bash.exe", "Git Bash"],
  ];

  async function save() {
    await api.saveSettings($state.snapshot(settings));
  }

  let checking = $state(false);
  async function checkForUpdates() {
    checking = true;
    try {
      const version = await api.checkForUpdates();
      checking = false;
      if (!version) return tell("Process Code is up to date.");
      const answer = await ask(`Process Code ${version} is available.`, "Install it now? The app restarts, and anything running in its terminals stops. Otherwise it's installed when you next quit.", ["Install and Restart", "Later"]);
      if (answer === "Install and Restart") await api.installUpdate();
    } catch (e) {
      checking = false;
      tell("Couldn't check for updates.", String(e));
    }
  }

  async function chooseProjects() {
    const folder = await pickFolder({ directory: true, title: "Projects folder" });
    if (typeof folder === "string") {
      settings.projectsFolder = folder;
      save();
    }
  }
</script>

<svelte:window onkeydown={(e) => e.key === "Escape" && onclose()} />

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="scrim" onclick={(e) => e.target === e.currentTarget && onclose()}>
  <div class="sheet" role="dialog" aria-label="Settings">
    <h2>Settings</h2>
    <label>
      <span>Appearance</span>
      <select bind:value={settings.appearance} onchange={save}>
        <option value="system">System</option>
        <option value="light">Light</option>
        <option value="dark">Dark</option>
      </select>
    </label>
    <label>
      <span>Code font</span>
      <select bind:value={settings.fontName} onchange={save}>
        {#each fonts as f}<option value={f}>{f || "Cascadia Mono"}</option>{/each}
      </select>
    </label>
    <label>
      <span>Size</span>
      <input type="number" min="10" max="20" bind:value={settings.fontSize} onchange={save} />
    </label>
    <label>
      <span>Agent</span>
      <select bind:value={settings.agentId} onchange={save}>
        {#each presets as p}<option value={p.id}>{p.name}</option>{/each}
        <option value="custom">Custom command…</option>
      </select>
    </label>
    {#if settings.agentId === "custom"}
      <label>
        <span>Command</span>
        <input bind:value={settings.customAgentCommand} onchange={save} placeholder="aider --model sonnet" spellcheck="false" />
      </label>
    {/if}
    <label class="check"><input type="checkbox" bind:checked={settings.startAgentOnOpen} onchange={save} /> Start the agent when a folder opens</label>
    <label class="check"><input type="checkbox" bind:checked={settings.continueConversation} onchange={save} /> Carry on the folder's last conversation (Claude Code)</label>
    <label class="check"><input type="checkbox" bind:checked={settings.margins} onchange={save} /> Keep the terminal's text to a centred column</label>
    <label class="check"><input type="checkbox" bind:checked={settings.spotlight} onchange={save} /> Focus mode: fade the bars when the terminal is alone</label>
    <label>
      <span>Shell</span>
      <select bind:value={settings.shell} onchange={save}>
        {#each shells as [value, title]}<option {value}>{title}</option>{/each}
        {#if !shells.some(([v]) => v === settings.shell)}<option value={settings.shell}>{settings.shell}</option>{/if}
      </select>
    </label>
    <label>
      <span>Projects folder</span>
      <span class="folder">
        <input value={settings.projectsFolder || "Documents\\GitHub"} readonly />
        <button class="button" onclick={chooseProjects}>Choose…</button>
      </span>
    </label>
    <p class="note">The shell applies to terminals opened from now on.</p>
    <div class="buttons">
      <button class="button" onclick={checkForUpdates} disabled={checking}>{checking ? "Checking…" : "Check for Updates…"}</button>
      <span class="grow"></span>
      <button class="button primary" onclick={onclose}>Done</button>
    </div>
  </div>
</div>

<style>
  .scrim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.28); display: flex; align-items: flex-start; justify-content: center; padding-top: 8vh; z-index: 90; }
  .sheet { width: min(520px, calc(100vw - 32px)); max-height: 84vh; overflow: auto; background: var(--bg); border: 1px solid var(--border); border-radius: 12px; padding: 20px; box-shadow: 0 16px 48px rgba(0, 0, 0, 0.28); }
  h2 { margin: 0 0 14px; font-size: 15px; }
  label { display: grid; grid-template-columns: 130px 1fr; align-items: center; gap: 10px; margin-bottom: 10px; }
  label > span:first-child { color: var(--secondary); }
  label.check { display: flex; gap: 8px; margin-left: 140px; }
  .folder { display: flex; gap: 8px; }
  .folder input { flex: 1; min-width: 0; }
  .note { color: var(--tertiary); font-size: 12px; margin: 12px 0 0 140px; }
  .buttons { display: flex; gap: 8px; margin-top: 12px; }
  .grow { flex: 1; }
  @media (max-width: 520px) { label { grid-template-columns: 1fr; } label.check, .note { margin-left: 0; } }
</style>
