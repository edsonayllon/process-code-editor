import { describe, expect, it } from "vitest";
import { bindings, chord, commandFor, terminalOverride, type KeyLike } from "./keymap";

function key(keys: string): KeyLike {
  const parts = keys.split("+");
  const last = parts.pop() || "+";
  const code = /^[A-Z]$/.test(last) ? `Key${last}` : { "=": "Equal", "-": "Minus", ",": "Comma", "\\": "Backslash" }[last];
  return {
    key: last.length === 1 ? last.toLowerCase() : last,
    code,
    ctrlKey: parts.includes("Ctrl"),
    altKey: parts.includes("Alt"),
    shiftKey: parts.includes("Shift"),
    metaKey: false,
  };
}

describe("keymap", () => {
  it("names keys by the key, not the shifted character", () => {
    expect(chord({ key: "J", code: "KeyJ", ctrlKey: true, altKey: false, shiftKey: true, metaKey: false })).toBe("Ctrl+Shift+J");
    expect(chord({ key: "+", code: "Equal", ctrlKey: true, altKey: false, shiftKey: true, metaKey: false })).toBe("Ctrl+Shift+=");
    expect(chord({ key: "F11", code: "F11", ctrlKey: false, altKey: false, shiftKey: false, metaKey: false })).toBe("F11");
  });

  it("leaves the shell's and the agent's keys to the terminal", () => {
    // Claude Code uses Ctrl+B (background), Ctrl+O (transcript) and Ctrl+J (new line).
    for (const k of ["C", "D", "R", "A", "E", "U", "L", "K", "W", "T", "S", "Z", "V", "B", "O", "J", "P", "N"]) {
      expect(commandFor(key(`Ctrl+${k}`), "terminal"), `Ctrl+${k}`).toBeUndefined();
    }
  });

  it("gives every command a form that works in the terminal", () => {
    expect(commandFor(key("Ctrl+Shift+J"), "terminal")).toBe("toggleFullTerminal");
    expect(commandFor(key("Ctrl+Shift+B"), "terminal")).toBe("toggleSidebar");
    expect(commandFor(key("Ctrl+Shift+P"), "terminal")).toBe("goToFile");
    expect(commandFor(key("Ctrl+Shift+O"), "terminal")).toBe("openFolder");
    expect(commandFor(key("Ctrl+,"), "terminal")).toBe("settings");
    const inTerminal = new Set(bindings.filter((b) => !b.only || b.only.includes("terminal")).map((b) => b.command));
    for (const b of bindings) {
      if (["save", "closeTab", "cycleView", "moveToSide", "undoTrash"].includes(b.command)) continue;
      expect(inTerminal.has(b.command), b.command).toBe(true);
    }
  });

  it("keeps the Mac's plain keys outside the terminal", () => {
    expect(commandFor(key("Ctrl+J"), "editor")).toBe("toggleFullTerminal");
    expect(commandFor(key("Ctrl+B"), "other")).toBe("toggleSidebar");
    expect(commandFor(key("Ctrl+P"), "editor")).toBe("goToFile");
    // CodeMirror deletes a line with Ctrl+Shift+K.
    expect(commandFor(key("Ctrl+Shift+K"), "editor")).toBeUndefined();
  });

  it("gives the terminal its Ctrl+Shift commands", () => {
    expect(commandFor(key("Ctrl+Shift+V"), "terminal")).toBe("paste");
    expect(commandFor(key("Ctrl+Shift+V"), "editor")).toBe("cycleView");
    expect(commandFor(key("Ctrl+Shift+C"), "terminal")).toBe("copy");
    expect(commandFor(key("Ctrl+Shift+T"), "terminal")).toBe("newTerminal");
    expect(commandFor(key("Ctrl+Shift+A"), "terminal")).toBe("agentTab");
  });

  it("runs the Mac's Cmd shortcuts as Ctrl outside the terminal", () => {
    expect(commandFor(key("Ctrl+W"), "editor")).toBe("closeTab");
    expect(commandFor(key("Ctrl+S"), "editor")).toBe("save");
    expect(commandFor(key("Ctrl+T"), "editor")).toBe("newTerminal");
    expect(commandFor(key("Ctrl+\\"), "editor")).toBe("moveToSide");
  });

  it("has no key that means two things in one place", () => {
    for (const where of ["terminal", "editor", "other"] as const) {
      const seen = new Map<string, string>();
      for (const b of bindings) {
        if (b.only && !b.only.includes(where)) continue;
        const before = seen.get(b.keys);
        expect(before === undefined || before === b.command, `${b.keys} in ${where}`).toBe(true);
        seen.set(b.keys, b.command);
      }
    }
  });

  it("sends Escape-Return for Shift+Enter", () => {
    expect(terminalOverride({ key: "Enter", ctrlKey: false, altKey: false, shiftKey: true, metaKey: false })).toBe("\x1b\r");
    expect(terminalOverride({ key: "Enter", ctrlKey: false, altKey: false, shiftKey: false, metaKey: false })).toBeUndefined();
  });
});
