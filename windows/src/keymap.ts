// One table decides every shortcut, and whether the app or the terminal gets a key.
//
// The Mac's ⌘X is Ctrl+X here and ⇧⌘X is Ctrl+Shift+X. But Ctrl+letter is also how a shell and an
// agent are driven (Ctrl+C, D, R, K, W, T, and Claude Code's Ctrl+B, O, J), so inside the terminal
// every plain Ctrl+letter goes to the terminal. The app keeps only keys no shell uses there (Ctrl+,
// Ctrl+Tab, Ctrl+= and -, Ctrl+`), and every command also has a Ctrl+Shift form that works in the
// terminal too, as Windows Terminal's commands do.

export type Command =
  | "toggleFullTerminal" | "toggleTerminal" | "toggleSidebar" | "toggleMargins" | "filesOrChanges"
  | "goToFile" | "agentTab" | "newTerminal" | "clearTerminal" | "nextTab" | "previousTab"
  | "cycleView" | "moveToSide" | "save" | "closeTab" | "closeWindow" | "biggerText" | "smallerText"
  | "newWindow" | "openFolder" | "settings" | "fullScreen" | "copy" | "paste" | "undoTrash";

export type Where = "terminal" | "editor" | "other";

export interface Binding {
  command: Command;
  /** "Ctrl+Shift+J": modifiers in the order Ctrl, Alt, Shift, then the key. */
  keys: string;
  /** Where the binding applies. Omitted: everywhere, the terminal included. */
  only?: Where[];
  /** What the shortcut table in the README calls it. */
  title: string;
}

const outside: Where[] = ["editor", "other"];

export const bindings: Binding[] = [
  { command: "toggleFullTerminal", keys: "Ctrl+J", only: outside, title: "Fill the window with the terminal / back" },
  { command: "toggleFullTerminal", keys: "Ctrl+Shift+J", title: "Fill the window with the terminal / back" },
  { command: "toggleTerminal", keys: "Ctrl+`", title: "Hide or show the terminal" },
  { command: "toggleSidebar", keys: "Ctrl+B", only: outside, title: "Hide or show the sidebar" },
  { command: "toggleSidebar", keys: "Ctrl+Shift+B", title: "Hide or show the sidebar" },
  { command: "toggleMargins", keys: "Ctrl+Shift+M", title: "Hide or show the margins" },
  { command: "filesOrChanges", keys: "Ctrl+Shift+G", title: "Files / Changes" },
  { command: "goToFile", keys: "Ctrl+P", only: outside, title: "Go to file" },
  { command: "goToFile", keys: "Ctrl+Shift+P", title: "Go to file" },
  { command: "agentTab", keys: "Ctrl+Shift+A", title: "Start the agent in a new tab" },
  { command: "newTerminal", keys: "Ctrl+Shift+T", title: "New terminal tab" },
  { command: "newTerminal", keys: "Ctrl+T", only: outside, title: "New terminal tab" },
  // In the editor CodeMirror's Ctrl+Shift+K deletes the line.
  { command: "clearTerminal", keys: "Ctrl+Shift+K", only: ["terminal"], title: "Clear the terminal" },
  { command: "nextTab", keys: "Ctrl+Tab", title: "Next tab (of the focused pane)" },
  { command: "previousTab", keys: "Ctrl+Shift+Tab", title: "Previous tab (of the focused pane)" },
  { command: "nextTab", keys: "Ctrl+PageDown", title: "Next tab (of the focused pane)" },
  { command: "previousTab", keys: "Ctrl+PageUp", title: "Previous tab (of the focused pane)" },
  // In the terminal Ctrl+Shift+V pastes.
  { command: "cycleView", keys: "Ctrl+Shift+V", only: outside, title: "Source, side by side, preview" },
  { command: "moveToSide", keys: "Ctrl+\\", only: outside, title: "Move the tab to the side / close the side" },
  { command: "save", keys: "Ctrl+S", only: outside, title: "Save" },
  { command: "closeTab", keys: "Ctrl+W", only: outside, title: "Close tab" },
  { command: "closeWindow", keys: "Ctrl+Shift+W", title: "Close window" },
  { command: "biggerText", keys: "Ctrl+=", title: "Bigger text" },
  { command: "biggerText", keys: "Ctrl+Shift+=", title: "Bigger text" },
  { command: "smallerText", keys: "Ctrl+-", title: "Smaller text" },
  { command: "newWindow", keys: "Ctrl+Shift+N", title: "New window (the projects list)" },
  { command: "openFolder", keys: "Ctrl+O", only: outside, title: "Open any folder" },
  { command: "openFolder", keys: "Ctrl+Shift+O", title: "Open any folder" },
  { command: "settings", keys: "Ctrl+,", title: "Settings" },
  { command: "fullScreen", keys: "F11", title: "Full screen" },
  { command: "copy", keys: "Ctrl+Shift+C", only: ["terminal"], title: "Copy from the terminal" },
  { command: "paste", keys: "Ctrl+Shift+V", only: ["terminal"], title: "Paste into the terminal" },
  { command: "undoTrash", keys: "Ctrl+Z", only: ["other"], title: "Put back what went to the Recycle Bin" },
];

export interface KeyLike {
  key: string;
  code?: string;
  ctrlKey: boolean;
  altKey: boolean;
  shiftKey: boolean;
  metaKey: boolean;
}

/** The key's name as the table writes it: "Ctrl+Shift+J", "Ctrl+=", "F11". */
export function chord(e: KeyLike): string {
  let key = e.key;
  // With Shift held, e.key is the shifted character ("J", "+", "|"); the code says which key it is.
  if (e.code?.startsWith("Key")) key = e.code.slice(3);
  else if (e.code?.startsWith("Digit")) key = e.code.slice(5);
  else if (e.code === "Equal") key = "=";
  else if (e.code === "Minus") key = "-";
  else if (e.code === "Comma") key = ",";
  else if (e.code === "Backslash") key = "\\";
  else if (e.code === "Slash") key = "/";
  else if (e.code === "BracketLeft") key = "[";
  else if (e.code === "BracketRight") key = "]";
  else if (e.code === "Backquote") key = "`";
  else if (key.length === 1) key = key.toUpperCase();
  const mods = [e.ctrlKey && "Ctrl", e.altKey && "Alt", e.shiftKey && "Shift"].filter(Boolean);
  return [...mods, key].join("+");
}

/** The command a key runs where the focus is, or undefined to leave the key alone. */
export function commandFor(e: KeyLike, where: Where): Command | undefined {
  if (e.metaKey) return undefined;
  const name = chord(e);
  return bindings.find((b) => b.keys === name && (!b.only || b.only.includes(where)))?.command;
}

/**
 * What the terminal should send for a key xterm.js would send differently, or undefined.
 * Shift+Enter starts a new line in an agent's prompt instead of sending it: Escape-Return,
 * which agents read as the same thing (the Mac app does the same).
 */
export function terminalOverride(e: KeyLike): string | undefined {
  if (e.key === "Enter" && e.shiftKey && !e.ctrlKey && !e.altKey && !e.metaKey) return "\x1b\r";
  return undefined;
}
