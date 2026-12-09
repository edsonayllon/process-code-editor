<script lang="ts">
  // One terminal tab's view: xterm.js on a pseudo console. Mounted once per tab and hidden while
  // another tab shows, so switching tabs never restarts anything.
  import { onDestroy, onMount } from "svelte";
  import { Channel } from "@tauri-apps/api/core";
  import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
  import { Terminal } from "@xterm/xterm";
  import { FitAddon } from "@xterm/addon-fit";
  import { Unicode11Addon } from "@xterm/addon-unicode11";
  import { WebglAddon } from "@xterm/addon-webgl";
  import "@xterm/xterm/css/xterm.css";
  import { api } from "./api";
  import Icon from "./Icon.svelte";
  import { commandFor, terminalOverride } from "./keymap";
  import type { Term, Workspace } from "./workspace.svelte";

  let { term, ws, visible }: { term: Term; ws: Workspace; visible: boolean } = $props();

  let host: HTMLDivElement;
  let xterm: Terminal;
  let fit: FitAddon;
  let observer: ResizeObserver;
  let unlisten: (() => void) | undefined;

  // The sixteen ANSI colours, from the Mac app's Theme.ansiColors.
  const dark = ["#484f58", "#ff7b72", "#3fb950", "#d29922", "#58a6ff", "#bc8cff", "#39c5cf", "#b1bac4",
                "#8b949e", "#ffa198", "#56d364", "#e3b341", "#79c0ff", "#d2a8ff", "#56d4dd", "#ffffff"];
  const light = ["#24292f", "#cf222e", "#116329", "#7d4e00", "#0969da", "#8250df", "#1b7c83", "#656d76",
                 "#57606a", "#a40e26", "#1a7f37", "#633c01", "#218bff", "#a475f9", "#3192aa", "#6e7781"];
  const names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"] as const;

  function theme() {
    const css = getComputedStyle(document.documentElement);
    const isDark = css.colorScheme.includes("dark");
    const ansi = isDark ? dark : light;
    const t: Record<string, string> = {
      background: css.getPropertyValue("--bg").trim(),
      foreground: css.getPropertyValue("--text").trim(),
      cursor: css.getPropertyValue("--accent").trim(),
      cursorAccent: css.getPropertyValue("--bg").trim(),
      selectionBackground: css.getPropertyValue("--selection").trim(),
    };
    names.forEach((n, i) => {
      t[n] = ansi[i];
      t["bright" + n[0].toUpperCase() + n.slice(1)] = ansi[i + 8];
    });
    return t;
  }

  function fontFamily() {
    const chosen = ws.settings?.fontName;
    return (chosen ? `"${chosen}", ` : "") + getComputedStyle(document.documentElement).getPropertyValue("--code-font");
  }

  function resize() {
    if (!visible || !host.offsetWidth || !host.offsetHeight) return;
    fit.fit();
    if (term.id !== null) api.resizeTerminal(term.id, xterm.cols, xterm.rows);
  }

  onMount(async () => {
    xterm = new Terminal({
      allowProposedApi: true,
      fontFamily: fontFamily(),
      fontSize: ws.settings?.fontSize ?? 13,
      lineHeight: 1.15,
      cursorBlink: true,
      scrollback: 10000,
      theme: theme(),
      macOptionIsMeta: true,
      windowsPty: navigator.userAgent.includes("Windows") ? { backend: "conpty" } : undefined,
    });
    fit = new FitAddon();
    xterm.loadAddon(fit);
    xterm.loadAddon(new Unicode11Addon());
    xterm.unicode.activeVersion = "11";
    xterm.open(host);
    try {
      xterm.loadAddon(new WebglAddon());
    } catch {
      // The DOM renderer works everywhere.
    }

    xterm.attachCustomKeyEventHandler((e) => {
      if (e.type !== "keydown") return true;
      const override = terminalOverride(e);
      if (override !== undefined) {
        if (term.id !== null) api.writeTerminal(term.id, override);
        e.preventDefault();
        return false;
      }
      // Ctrl+C copies when there's a selection, as in Windows Terminal; otherwise it's the shell's.
      if (e.ctrlKey && !e.shiftKey && !e.altKey && e.code === "KeyC" && xterm.hasSelection()) {
        navigator.clipboard.writeText(xterm.getSelection());
        xterm.clearSelection();
        return false;
      }
      // Ctrl+V pastes text. Agents read images from the clipboard on their own key (Alt+V).
      if (e.ctrlKey && !e.shiftKey && !e.altKey && e.code === "KeyV") {
        e.preventDefault();
        navigator.clipboard.readText().then((t) => t && xterm.paste(t));
        return false;
      }
      // The app's own shortcuts go to the window, not the shell.
      return commandFor(e, "terminal") === undefined;
    });
    xterm.onData((data) => {
      if (term.id !== null) api.writeTerminal(term.id, data);
    });
    xterm.textarea?.addEventListener("focus", () => (ws.focus = "terminal"));

    term.paste = (text) => xterm.paste(text);
    term.focus = () => xterm.focus();
    term.clear = () => xterm.clear();

    observer = new ResizeObserver(() => resize());
    observer.observe(host);
    fit.fit();

    unlisten = await getCurrentWebviewWindow().listen<number>("terminal-exit", (e) => {
      if (e.payload === term.id) {
        term.exited = true;
        xterm.write("\r\n\x1b[2m[The shell has exited.]\x1b[0m\r\n");
      }
    });

    const output = new Channel<ArrayBuffer>();
    let first = true;
    output.onmessage = (data) => {
      const bytes = new Uint8Array(data);
      if (first) {
        first = false;
        api.trace(`terminal ${term.id} first output: ${bytes.length} bytes`);
      }
      xterm.write(bytes);
    };
    try {
      const started = await api.startTerminal(ws.root, term.withAgent, term.startedWithFolder, xterm.cols, xterm.rows, output);
      term.id = started.id;
      api.trace(`terminal started: id=${started.id} shell=${started.shell} title=${started.title}`);
      if (!term.withAgent) term.title = started.title;
      term.installCommand = started.installCommand;
      // Looks for the agent as its terminal will, alongside the terminal starting.
      if (term.withAgent && started.installCommand && ws.agent) {
        const program = ws.agent.command.split(/\s+/)[0];
        const found = await api.agentInstalled(ws.root, program);
        if (found === false && !(await api.terminalBusy(started.id))) term.agentMissing = true;
      }
    } catch (e) {
      xterm.write(`\x1b[31m${String(e)}\x1b[0m\r\n`);
      term.exited = true;
    }
    if (visible) xterm.focus();
  });

  $effect(() => {
    if (visible && xterm) queueMicrotask(() => { resize(); xterm.focus(); });
  });

  $effect(() => {
    const s = ws.settings;
    if (!xterm || !s) return;
    xterm.options.fontSize = s.fontSize;
    xterm.options.fontFamily = fontFamily();
    queueMicrotask(resize);
  });

  // The appearance can change under the window (Settings, or the system's dark mode).
  const media = matchMedia("(prefers-color-scheme: dark)");
  const retheme = () => xterm && (xterm.options.theme = theme());
  media.addEventListener("change", retheme);
  $effect(() => {
    void ws.settings?.appearance;
    queueMicrotask(retheme);
  });

  async function install() {
    if (term.id === null || !term.installCommand) return;
    // Typed only at the prompt, never into a program that's running.
    if (await api.terminalBusy(term.id)) {
      xterm.focus();
      return;
    }
    term.agentMissing = false;
    api.writeTerminal(term.id, term.installCommand + "\r");
    xterm.focus();
  }

  onDestroy(() => {
    observer?.disconnect();
    unlisten?.();
    media.removeEventListener("change", retheme);
    xterm?.dispose();
  });
</script>

<div class="terminal" class:hidden={!visible} class:margins={ws.settings?.margins}>
  {#if term.agentMissing}
    <div class="missing">
      <span>{ws.agent?.name} isn't installed.</span>
      <button class="button primary" onclick={install}>Install {ws.agent?.name}</button>
      <button class="icon-button" aria-label="Dismiss" onclick={() => (term.agentMissing = false)}><Icon name="close" size={14} /></button>
    </div>
  {/if}
  <div class="host" bind:this={host}></div>
</div>

<style>
  .terminal { position: absolute; inset: 0; display: flex; flex-direction: column; background: var(--bg); }
  .terminal.hidden { visibility: hidden; pointer-events: none; }
  .host { flex: 1; min-height: 0; padding: 6px 0 0 12px; font-family: var(--code-font); font-size: var(--code-size); }
  .terminal.margins .host { max-width: calc(120ch + 24px); width: 100%; margin: 0 auto; }
  .missing { display: flex; align-items: center; gap: 10px; padding: 8px 12px; border-bottom: 1px solid var(--border); background: var(--panel); }
  .missing span { flex: 1; color: var(--secondary); }
  :global(.xterm .xterm-viewport) { background-color: transparent !important; }
</style>
