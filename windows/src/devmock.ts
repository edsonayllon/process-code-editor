// Development only: when the page is opened in an ordinary browser (`npm run dev`, then
// http://localhost:1420/?view=workspace&root=C:\demo), the Rust side is stood in for with sample
// data, so the layout can be looked at and screenshotted without building the app.
import { mockIPC, mockWindows } from "@tauri-apps/api/mocks";

const root = new URLSearchParams(location.search).get("root") ?? "C:\\demo";
const sep = root.includes("\\") ? "\\" : "/";
const files: Record<string, string> = {
  "README.md": "# Demo\n\nSome `code` and **bold**, and [a link](https://example.com).\n\n```rust\nfn main() { println!(\"hi\"); }\n```\n\n- [x] done\n- [ ] not yet\n",
  "src/main.rs": "fn main() {\n    let x = 42; // the answer\n    println!(\"{}\", x);\n}\n",
  "src/lib.rs": "pub fn add(a: i32, b: i32) -> i32 {\n    a + b\n}\n",
  "notes.txt": "new file\n",
  "package.json": '{\n  "name": "demo",\n  "version": "1.0.0"\n}\n',
};
const settings = {
  appearance: new URLSearchParams(location.search).get("appearance") ?? "system",
  fontName: "", fontSize: 13, margins: true, spotlight: true, agentId: "claude", customAgentCommand: "",
  startAgentOnOpen: true, continueConversation: true, shell: "", projectsFolder: "", otherFolders: [], githubLineClosed: false, lastOpened: {},
};
const claude = { id: "claude", name: "Claude Code", command: "claude", resumeCommand: "claude --continue" };

mockWindows("main");
mockIPC(
  (cmd, args) => {
    const a = args as Record<string, unknown>;
    const rel = (p: string) => p.slice(root.length + 1).replace(/\\/g, "/");
    switch (cmd) {
      case "settings_get": return settings;
      case "agents": return { presets: [claude, { id: "codex", name: "Codex", command: "codex", resumeCommand: null }], current: claude, shell: "pwsh.exe" };
      case "terminal_start": return { id: 1, title: "Claude Code", shell: "pwsh.exe", installCommand: "irm https://claude.ai/install.ps1 | iex" };
      case "agent_installed": return true;
      case "terminal_busy": return false;
      case "files_list": return Object.keys(files);
      case "files_read_dir": {
        const dir = a.dir === root ? "" : rel(a.dir as string);
        const names = new Map<string, boolean>();
        for (const f of Object.keys(files)) {
          if (dir && !f.startsWith(dir + "/")) continue;
          const rest = dir ? f.slice(dir.length + 1) : f;
          const [head, ...tail] = rest.split("/");
          names.set(head, tail.length > 0);
        }
        return [...names].sort((x, y) => Number(y[1]) - Number(x[1]) || x[0].localeCompare(y[0]));
      }
      case "file_read": return { text: files[rel(a.path as string)] ?? "", crlf: false, modified: 1 };
      case "file_modified": return 1;
      case "file_exists": return true;
      case "git_status":
        return { isRepository: true, branch: "main", ahead: 1, behind: 0, entries: { "README.md": "modified", "notes.txt": "untracked" }, changedDirectories: [], enclosingState: null };
      case "drafts_for_root": return [];
      case "markdown_html":
        return (a.text as string)
          .replace(/^# (.*)$/m, "<h1>$1</h1>")
          .replace(/```rust\n([\s\S]*?)```/, '<pre><code class="language-rust">$1</code></pre>')
          .replace(/`([^`]+)`/g, "<code>$1</code>")
          .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>");
      case "projects_list":
        return ["ai-todo-app", "process-code-editor", "sudoku-cube"].map((name, i) => ({
          path: `C:\\Users\\me\\Documents\\GitHub\\${name}`, name, isRepository: true, isExternal: false, branch: i === 1 ? "windows" : "main",
          remote: `https://github.com/me/${name}`, slug: `me/${name}`, webUrl: `https://github.com/me/${name}`,
          changes: i, ahead: i === 2 ? 2 : 0, behind: 0, hasCommits: true, lastCommit: Date.now() / 1000 - i * 90000,
          lastOpened: null, isOpen: i === 1,
        }));
      case "projects_private": return { "me/ai-todo-app": true };
      case "github_state": return "signedOut";
      default: return null;
    }
  },
  { shouldMockEvents: true },
);

export const mockRoot = root + sep;
