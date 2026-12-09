// Everything about one open folder: its files and git status, the open files and their drafts, the
// terminal tabs and how the window is divided. The Mac app's Workspace.swift.

import { SvelteMap, SvelteSet } from "svelte/reactivity";
import type { EditorView } from "@codemirror/view";
import { api, baseName, join, relativeTo, type GitStatus, type Settings, type GitState, type Agent } from "./api";
import { ask, tell } from "./questions.svelte";
import { languageForFile } from "./syntax";

export type Kind = "text" | "image" | "pdf" | "video" | "audio";
export type View = "source" | "split" | "preview";
export type Focus = "terminal" | "editor" | "other";

const kinds: Record<string, Kind> = {};
for (const e of "png jpg jpeg gif webp bmp ico avif".split(" ")) kinds[e] = "image";
for (const e of "mp4 m4v mov webm mkv".split(" ")) kinds[e] = "video";
for (const e of "mp3 wav m4a ogg flac aac".split(" ")) kinds[e] = "audio";
kinds.pdf = "pdf";

export function kindOf(path: string): Kind {
  const name = baseName(path).toLowerCase();
  const dot = name.lastIndexOf(".");
  return (dot > 0 && kinds[name.slice(dot + 1)]) || "text";
}

/** Files that have a preview besides their source: Markdown, and LaTeX's PDF. */
export function hasPreview(path: string): boolean {
  const name = languageForFile(path).name;
  return name === "Markdown" || isTeX(path);
}

/** A LaTeX document, which builds to PDF on save (not a .sty or .bib it uses). */
export function isTeX(path: string): boolean {
  return /\.(tex|ltx)$/i.test(path);
}

export class Doc {
  readonly path: string;
  readonly name: string;
  readonly kind: Kind;
  text = $state("");
  saved = $state("");
  crlf = false;
  /** When the file on disk was last changed as the text was loaded or saved (ms since 1970). */
  diskDate: number | null = null;
  /** Bumped when the text is replaced from outside the editor (a reload), so it refreshes. */
  revision = $state(0);
  /** The file changed on disk while there were unsaved changes: Keep Mine or Reload. */
  changedOnDisk = $state(false);
  error = $state<string | null>(null);
  view = $state<View>("source");
  /** Bumped to make the media in a preview load again (a video rendered again). */
  mediaRevision = $state(0);
  /** The file's editor, kept while its tab is open so undo, the caret and the scroll position
   * survive switching tabs and views. Created by Editor.svelte, destroyed when the tab closes. */
  editor: EditorView | undefined;
  scrollTop = 0;
  /** LaTeX: the PDF it builds to, whether a build is running, and why the last one failed. */
  pdf = $state<string | null>(null);
  building = $state(false);
  buildLog = $state<string | null>(null);
  /** A video's element while it shows, and where it was, so one rendered again comes back there. */
  video: HTMLVideoElement | null = null;
  videoTime = 0;
  /** The pane the file is showing in, for the editor to report focus. */
  pane: "active" | "side" = "active";

  constructor(path: string) {
    this.path = path;
    this.name = baseName(path);
    this.kind = kindOf(path);
  }

  get dirty() {
    return this.kind === "text" && this.text !== this.saved;
  }
}

/** One terminal tab. The xterm view and its process live outside the components that show it. */
export class Term {
  readonly key = crypto.randomUUID();
  id = $state<number | null>(null);
  title = $state("");
  readonly withAgent: boolean;
  readonly startedWithFolder: boolean;
  installCommand = $state<string | null>(null);
  agentMissing = $state(false);
  exited = $state(false);
  /** Set by the terminal view: write text into the terminal as if pasted, focus it, clear it. */
  paste: (text: string) => void = () => {};
  focus: () => void = () => {};
  clear: () => void = () => {};

  constructor(withAgent: boolean, startedWithFolder: boolean, title: string) {
    this.withAgent = withAgent;
    this.startedWithFolder = startedWithFolder;
    this.title = title;
  }
}

export class Workspace {
  readonly root: string;
  readonly name: string;
  settings = $state<Settings | null>(null);
  agent = $state<Agent | null>(null);

  docs = $state<Doc[]>([]);
  active = $state<string | null>(null);
  side = $state<string | null>(null);
  /** The pane the keyboard last worked in, for Ctrl+Tab and Ctrl+W. */
  focusedPane = $state<"active" | "side">("active");

  terminals = $state<Term[]>([]);
  activeTerminal = $state<string | null>(null);
  terminalShown = $state(true);
  terminalFull = $state(false);
  terminalHeight = $state(320);

  sidebarShown = $state(true);
  sidebarMode = $state<"files" | "changes">("files");
  sidebarWidth = $state(260);
  goToFile = $state(false);

  git = $state<GitStatus | null>(null);
  gitAnswered = $state(true);
  files = $state<string[]>([]);
  expanded = new SvelteSet<string>([""]);
  children = new SvelteMap<string, [string, boolean][]>();
  selectedRow = $state<string | null>(null);

  focus: Focus = "other";
  /** Types paths into the current terminal; set by the window. */
  dropOnTerminal: (paths: string[]) => void = () => {};
  /** A sidebar row being dragged, for the label that follows the pointer. */
  dragging = $state<{ name: string; x: number; y: number } | null>(null);
  private draftTimers = new Map<string, number>();
  private refreshTimer = 0;

  constructor(root: string) {
    this.root = root;
    this.name = baseName(root);
  }

  // MARK: Start

  async start() {
    this.settings = await api.settings();
    this.agent = (await api.agents()).current;
    const s = this.settings;
    // The folder opens with the agent running, carrying on its last conversation if Settings says so.
    this.terminals = [new Term(s.startAgentOnOpen && !!this.agent, true, s.startAgentOnOpen && this.agent ? this.agent.name : "Terminal")];
    this.activeTerminal = this.terminals[0].key;
    await this.restoreDrafts();
    this.refresh();
    api.watch(this.root).catch(() => {});
  }

  async restoreDrafts() {
    for (const draft of await api.drafts(this.root)) {
      const doc = new Doc(draft.path);
      await this.load(doc);
      const onDisk = await api.modified(draft.path);
      if (doc.error && !(await api.exists(draft.path))) {
        doc.error = null;
        doc.saved = "";
      }
      doc.text = draft.text;
      doc.diskDate = draft.diskDate;
      doc.changedOnDisk = onDisk !== null && draft.diskDate !== null && onDisk !== draft.diskDate && doc.text !== doc.saved;
      doc.revision++;
      this.docs.push(doc);
      this.active ??= doc.path;
    }
  }

  // MARK: Files and git

  refresh() {
    clearTimeout(this.refreshTimer);
    this.refreshTimer = window.setTimeout(async () => {
      const [status, files] = await Promise.all([api.gitStatus(this.root), api.listFiles(this.root)]);
      this.gitAnswered = status !== null;
      this.git = status;
      this.files = files;
      for (const dir of [...this.expanded]) this.loadChildren(dir);
    }, 120);
  }

  async loadChildren(dir: string) {
    this.children.set(dir, await api.readDir(dir ? join(this.root, dir) : this.root));
  }

  toggleFolder(dir: string) {
    if (this.expanded.has(dir)) this.expanded.delete(dir);
    else {
      this.expanded.add(dir);
      this.loadChildren(dir);
    }
  }

  /** The git state of a file or folder (relative, "/" separators, no trailing slash). */
  stateOf(path: string, isDir: boolean): GitState | undefined {
    const g = this.git;
    if (!g) return undefined;
    const own = (isDir ? g.entries[path + "/"] : undefined) ?? g.entries[path];
    if (own) return own;
    if (g.enclosingState) return g.enclosingState;
    const parts = path.split("/");
    let prefix = "";
    for (const part of parts.slice(0, -1)) {
      prefix += part + "/";
      const s = g.entries[prefix];
      if (s === "untracked" || s === "ignored") return s;
    }
    if (isDir && g.changedDirectories.includes(path)) return "modified";
    return undefined;
  }

  get changes(): [string, GitState][] {
    const g = this.git;
    if (!g) return [];
    return Object.entries(g.entries)
      .filter(([, s]) => s !== "ignored")
      .sort(([a], [b]) => a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" }));
  }

  /** Something changed on disk: reload files that weren't edited, flag those that were. */
  async changed(paths: string[]) {
    this.refresh();
    for (const doc of this.docs) {
      if (!paths.some((p) => samePath(p, doc.path))) continue;
      const onDisk = await api.modified(doc.path);
      if (onDisk === null || onDisk === doc.diskDate) continue;
      if (doc.kind !== "text") {
        doc.diskDate = onDisk;
        doc.mediaRevision++;
      } else if (!doc.dirty) {
        await this.load(doc);
        doc.revision++;
      } else {
        doc.changedOnDisk = true;
      }
    }
  }

  // MARK: Documents

  doc(path: string | null): Doc | undefined {
    return path === null ? undefined : this.docs.find((d) => d.path === path);
  }

  async load(doc: Doc) {
    if (doc.kind !== "text") {
      doc.diskDate = await api.modified(doc.path);
      return;
    }
    try {
      const loaded = await api.readFile(doc.path);
      doc.text = loaded.text;
      doc.saved = loaded.text;
      doc.crlf = loaded.crlf;
      doc.diskDate = loaded.modified;
      doc.error = null;
      doc.changedOnDisk = false;
    } catch (e) {
      doc.error = String(e);
    }
  }

  /** Opens a file in the main pane, or with `toSide` beside the one showing. */
  async open(path: string, toSide = false) {
    let doc = this.doc(path);
    if (!doc) {
      doc = new Doc(path);
      await this.load(doc);
      if (isTeX(path)) {
        doc.pdf = await api.latexPdf(path);
        // A document with a PDF already opens beside it, as on the Mac.
        if (doc.pdf) doc.view = "split";
      }
      // Inserted after the tab that's showing, as browsers do.
      const at = this.docs.findIndex((d) => d.path === this.active);
      this.docs.splice(at < 0 ? this.docs.length : at + 1, 0, doc);
    }
    this.show(path, toSide);
    // Opening a file brings the editor back from a full-height terminal.
    this.terminalFull = false;
  }

  /** The Mac app's Panes.show. */
  show(id: string, toSide: boolean) {
    const ids = this.docs.map((d) => d.path);
    if (!toSide || this.active === null) {
      if (this.side !== id) this.active = id;
      this.focusedPane = this.side === id ? "side" : "active";
      return;
    }
    if (this.active === id) {
      const other = this.side ?? neighbour(id, ids);
      if (other === undefined) return;
      this.active = other;
    }
    this.side = id;
    this.focusedPane = "side";
  }

  /** Moves the focused tab to the side, or closes the side. */
  toggleSide() {
    if (this.side) {
      this.side = null;
      this.focusedPane = "active";
    } else if (this.active) {
      this.show(this.active, true);
    }
  }

  async close(path: string) {
    const doc = this.doc(path);
    if (!doc) return;
    if (doc.dirty) {
      const answer = await ask(`Save the changes to “${doc.name}”?`, "Your changes will be lost if you don't save them.", ["Save", "Don't Save", "Cancel"]);
      if (answer === "Save") {
        if (!(await this.save(doc))) return;
      } else if (answer !== "Don't Save") return;
    }
    api.removeDraft(doc.path);
    const ids = this.docs.map((d) => d.path);
    if (this.side === path) this.side = null;
    if (this.active === path) {
      this.active = neighbour(path, ids.filter((i) => i !== this.side)) ?? this.side;
      if (this.active === this.side) this.side = null;
    }
    this.docs = this.docs.filter((d) => d.path !== path);
    doc.editor?.destroy();
    doc.editor = undefined;
  }

  async save(doc: Doc | undefined = this.doc(this.focusedPane === "side" ? this.side : this.active)): Promise<boolean> {
    if (!doc || doc.kind !== "text") return false;
    try {
      doc.diskDate = await api.writeFile(doc.path, doc.text, doc.crlf);
      doc.saved = doc.text;
      doc.changedOnDisk = false;
      api.removeDraft(doc.path);
      this.refresh();
      if (isTeX(doc.path)) this.build(doc);
      return true;
    } catch (e) {
      await tell(`“${doc.name}” couldn't be saved.`, String(e));
      return false;
    }
  }

  /** Saving a LaTeX file builds it; the PDF beside it shows the result. */
  async build(doc: Doc) {
    if (doc.building) return;
    doc.building = true;
    const result = await api.latexBuild(doc.path, this.root);
    doc.building = false;
    doc.buildLog = result.succeeded ? null : result.log;
    if (result.pdf) {
      doc.pdf = result.pdf;
      doc.mediaRevision++;
      if (doc.view === "source") doc.view = "split";
    }
  }

  async reload(doc: Doc) {
    await this.load(doc);
    doc.revision++;
    api.removeDraft(doc.path);
  }

  keepMine(doc: Doc) {
    doc.changedOnDisk = false;
    api.modified(doc.path).then((d) => {
      doc.diskDate = d;
      this.keepDraft(doc);
    });
  }

  /** Keeps the unsaved text on disk a moment after typing stops. */
  edited(doc: Doc, text: string) {
    doc.text = text;
    clearTimeout(this.draftTimers.get(doc.path));
    this.draftTimers.set(doc.path, window.setTimeout(() => this.keepDraft(doc), 300));
  }

  keepDraft(doc: Doc) {
    this.draftTimers.delete(doc.path);
    if (doc.dirty) api.writeDraft({ root: this.root, path: doc.path, text: doc.text, diskDate: doc.diskDate });
    else api.removeDraft(doc.path);
  }

  /** Writes every draft now, before the window closes. */
  async flushDrafts() {
    for (const [path, timer] of this.draftTimers) {
      clearTimeout(timer);
      const doc = this.doc(path);
      if (doc) this.keepDraft(doc);
    }
    await Promise.all(this.docs.filter((d) => d.dirty).map((d) => api.writeDraft({ root: this.root, path: d.path, text: d.text, diskDate: d.diskDate })));
  }

  cycleTab(step: number) {
    const ids = this.docs.map((d) => d.path).filter((p) => p !== (this.focusedPane === "side" ? this.active : this.side));
    const current = this.focusedPane === "side" ? this.side : this.active;
    if (ids.length === 0 || current === null) return;
    const next = ids[(ids.indexOf(current) + step + ids.length) % ids.length];
    if (this.focusedPane === "side") this.side = next;
    else this.active = next;
  }

  cycleView() {
    const doc = this.doc(this.focusedPane === "side" ? this.side : this.active);
    if (!doc || !hasPreview(doc.path)) return;
    doc.view = doc.view === "source" ? "split" : doc.view === "split" ? "preview" : "source";
  }

  /** Both panes show a video: they can be played together. */
  get twoVideos(): [Doc, Doc] | undefined {
    const a = this.doc(this.active), b = this.doc(this.side);
    return a?.kind === "video" && b?.kind === "video" ? [a, b] : undefined;
  }

  /** Plays both videos from the same moment: the main pane's. */
  playBoth() {
    const pair = this.twoVideos;
    const [a, b] = [pair?.[0].video, pair?.[1].video];
    if (!a || !b) return;
    b.currentTime = Math.min(a.currentTime, b.duration || a.currentTime);
    a.play();
    b.play();
  }

  /** Takes both videos back to the start. */
  rewindBoth() {
    for (const doc of this.twoVideos ?? []) {
      if (!doc.video) continue;
      doc.video.pause();
      doc.video.currentTime = 0;
    }
  }

  relative(path: string) {
    return relativeTo(this.root, path);
  }

  // MARK: Terminals

  newTerminal(withAgent: boolean) {
    const term = new Term(withAgent && !!this.agent, false, withAgent && this.agent ? this.agent.name : "Terminal");
    this.terminals.push(term);
    this.activeTerminal = term.key;
    this.terminalShown = true;
  }

  async closeTerminal(term: Term) {
    if (term.id !== null && !term.exited && (await api.terminalBusy(term.id))) {
      const answer = await ask(`Close “${term.title}”?`, "Something is still running in it, and closing the tab stops it.", ["Close", "Cancel"], "Close");
      if (answer !== "Close") return;
    }
    if (term.id !== null) api.closeTerminal(term.id);
    const index = this.terminals.indexOf(term);
    this.terminals = this.terminals.filter((t) => t !== term);
    if (this.activeTerminal === term.key) this.activeTerminal = this.terminals[Math.min(index, this.terminals.length - 1)]?.key ?? null;
    if (this.terminals.length === 0) this.terminalFull = false;
  }

  get currentTerminal(): Term | undefined {
    return this.terminals.find((t) => t.key === this.activeTerminal);
  }

  cycleTerminal(step: number) {
    const i = this.terminals.findIndex((t) => t.key === this.activeTerminal);
    if (i < 0) return;
    this.activeTerminal = this.terminals[(i + step + this.terminals.length) % this.terminals.length].key;
  }

  /** Ctrl+J: the terminal fills the window, or the editor comes back. */
  toggleFullTerminal() {
    if (this.terminals.length === 0) this.newTerminal(false);
    if (!this.terminalShown) {
      this.terminalShown = true;
      this.terminalFull = true;
    } else {
      this.terminalFull = !this.terminalFull;
    }
    queueMicrotask(() => this.currentTerminal?.focus());
  }

  toggleTerminal() {
    if (this.terminals.length === 0) this.newTerminal(false);
    this.terminalShown = !this.terminalShown;
    if (!this.terminalShown) this.terminalFull = false;
  }

  /** Focus mode: the sidebar hidden and the terminal alone, with Spotlight on. */
  get focusMode(): boolean {
    return !!this.settings?.spotlight && !this.sidebarShown && this.terminalShown && (this.terminalFull || this.docs.length === 0);
  }
}

export function samePath(a: string, b: string): boolean {
  const n = (p: string) => p.replace(/\\/g, "/").replace(/\/+$/, "");
  const windows = /^[A-Za-z]:/.test(a) || a.includes("\\");
  return windows ? n(a).toLowerCase() === n(b).toLowerCase() : n(a) === n(b);
}

/** The tab that takes a closing tab's place: the one after it, or the last. */
function neighbour(id: string, ids: string[]): string | undefined {
  const index = ids.indexOf(id);
  if (index < 0) return ids[ids.length - 1];
  const rest = ids.filter((i) => i !== id);
  return rest.length === 0 ? undefined : rest[Math.min(index, rest.length - 1)];
}
