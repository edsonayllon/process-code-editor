// Typed calls into the Rust side.
import { Channel, invoke } from "@tauri-apps/api/core";

export type GitState = "modified" | "added" | "untracked" | "deleted" | "renamed" | "conflicted" | "ignored";

export interface GitStatus {
  isRepository: boolean;
  branch: string | null;
  ahead: number;
  behind: number;
  entries: Record<string, GitState>;
  changedDirectories: string[];
  enclosingState: GitState | null;
}

export interface Settings {
  appearance: "system" | "light" | "dark";
  fontName: string;
  fontSize: number;
  margins: boolean;
  spotlight: boolean;
  agentId: string;
  customAgentCommand: string;
  startAgentOnOpen: boolean;
  continueConversation: boolean;
  shell: string;
  projectsFolder: string;
  otherFolders: string[];
  githubLineClosed: boolean;
  lastOpened: Record<string, number>;
}

export interface Agent { id: string; name: string; command: string; resumeCommand: string | null }
export interface AgentInfo { presets: Agent[]; current: Agent | null; shell: string }
export interface Started { id: number; title: string; shell: string; installCommand: string | null }
export interface Loaded { text: string; crlf: boolean; modified: number | null }
export interface Draft { root: string; path: string; text: string; diskDate: number | null }

export interface Project {
  path: string;
  name: string;
  isRepository: boolean;
  isExternal: boolean;
  branch: string | null;
  remote: string | null;
  slug: string | null;
  webUrl: string | null;
  changes: number;
  ahead: number;
  behind: number;
  hasCommits: boolean;
  lastCommit: number | null;
  lastOpened: number | null;
  isOpen: boolean;
}
export interface RemoteRepo { nameWithOwner: string; isPrivate: boolean }
export type GitHubState = "ready" | "notInstalled" | "signedOut" | "unknown";

export const api = {
  trace: (message: string) => invoke<void>("trace", { message }).catch(() => {}),
  openFolder: (path: string) => invoke<void>("open_folder", { path }),
  newWindow: () => invoke<void>("new_window"),
  settings: () => invoke<Settings>("settings_get"),
  saveSettings: (settings: Settings) => invoke<void>("settings_set", { settings }),
  agents: () => invoke<AgentInfo>("agents"),

  startTerminal: (root: string, withAgent: boolean, startedWithFolder: boolean, cols: number, rows: number, output: Channel<ArrayBuffer>) =>
    invoke<Started>("terminal_start", { root, withAgent, startedWithFolder, cols, rows, output }),
  writeTerminal: (id: number, data: string) => invoke<void>("terminal_write", { id, data }),
  resizeTerminal: (id: number, cols: number, rows: number) => invoke<void>("terminal_resize", { id, cols, rows }),
  closeTerminal: (id: number) => invoke<void>("terminal_close", { id }),
  terminalBusy: (id: number) => invoke<boolean>("terminal_busy", { id }),
  agentInstalled: (root: string, program: string) => invoke<boolean | null>("agent_installed", { root, program }),

  listFiles: (root: string) => invoke<string[]>("files_list", { root }),
  readDir: (dir: string) => invoke<[string, boolean][]>("files_read_dir", { dir }),
  readFile: (path: string) => invoke<Loaded>("file_read", { path }),
  writeFile: (path: string, text: string, crlf: boolean) => invoke<number | null>("file_write", { path, text, crlf }),
  modified: (path: string) => invoke<number | null>("file_modified", { path }),
  exists: (path: string) => invoke<boolean>("file_exists", { path }),
  isFolder: (path: string) => invoke<boolean>("is_folder", { path }),
  gitStatus: (root: string) => invoke<GitStatus | null>("git_status", { root }),
  watch: (root: string) => invoke<void>("watch", { root }),

  writeDraft: (draft: Draft) => invoke<boolean>("draft_write", { draft }),
  removeDraft: (path: string) => invoke<void>("draft_remove", { path }),
  drafts: (root: string) => invoke<Draft[]>("drafts_for_root", { root }),

  markdown: (text: string) => invoke<string>("markdown_html", { text }),
  latexBuild: (tex: string, root: string) => invoke<{ succeeded: boolean; log: string; pdf: string | null }>("latex_build", { tex, root }),
  latexPdf: (tex: string) => invoke<string | null>("latex_pdf", { tex }),
  trash: (path: string) => invoke<void>("trash_path", { path }),
  undoTrash: () => invoke<string | null>("trash_undo"),
  trashWarnings: (path: string) => invoke<string[]>("trash_warnings", { path }),
  reveal: (path: string) => invoke<void>("reveal", { path }),
  openUrl: (url: string) => invoke<void>("open_url", { url }),

  projects: () => invoke<Project[]>("projects_list"),
  openFolders: () => invoke<string[]>("open_folders"),
  privacy: (remotes: string[]) => invoke<Record<string, boolean>>("projects_private", { remotes }),
  forgetProject: (path: string) => invoke<void>("projects_forget", { path }),
  projectTrashWarnings: (path: string) => invoke<string[]>("projects_trash_warnings", { path }),
  trashProject: (path: string) => invoke<void>("projects_trash", { path }),
  clone: (source: string, name: string) => invoke<string>("projects_clone", { source, name }),
  createRepo: (name: string, publish: "private" | "public" | null) => invoke<string>("projects_create", { name, publish }),
  publish: (path: string, isPrivate: boolean) => invoke<string>("projects_publish", { path, private: isPrivate }),
  githubRepos: () => invoke<RemoteRepo[]>("github_repos"),
  githubState: () => invoke<GitHubState>("github_state"),
  githubInstallCommand: () => invoke<string>("github_install_command"),
  githubInstall: () => invoke<void>("github_install"),
  githubSignIn: () => invoke<void>("github_sign_in"),
  checkForUpdates: () => invoke<string | null>("check_for_updates"),
  installUpdate: () => invoke<void>("install_update"),
};

/** The path's last component, whichever slash it uses. */
export const baseName = (path: string) => path.split(/[\\/]/).filter(Boolean).pop() ?? path;

/** The separator the root uses, so joined paths look native. */
export function join(root: string, relative: string): string {
  const sep = root.includes("\\") ? "\\" : "/";
  const rel = sep === "\\" ? relative.replace(/\//g, "\\") : relative;
  return root.endsWith(sep) ? root + rel : root + sep + rel;
}

/** `path` relative to `root` with "/" separators, or undefined outside it. */
export function relativeTo(root: string, path: string): string | undefined {
  const norm = (p: string) => p.replace(/\\/g, "/").replace(/\/+$/, "");
  const r = norm(root), p = norm(path);
  const windows = root.includes("\\") || /^[A-Za-z]:/.test(root);
  const [rk, pk] = windows ? [r.toLowerCase(), p.toLowerCase()] : [r, p];
  if (pk === rk) return "";
  if (!pk.startsWith(rk + "/")) return undefined;
  return p.slice(r.length + 1);
}
