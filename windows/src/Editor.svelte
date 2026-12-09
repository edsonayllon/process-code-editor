<script lang="ts" module>
  import type { EditorView as View, } from "@codemirror/view";
  import type { Compartment as Slot } from "@codemirror/state";
  // Kept beside each file's view, which outlives the component showing it: the revision of the
  // text it holds, and the slot its font goes in.
  const seen = new WeakMap<View, number>();
  const fonts = new WeakMap<View, Slot>();
</script>

<script lang="ts">
  // A text file's editor: CodeMirror, coloured by the port of the Mac app's scanner, with the
  // file's own indentation.
  import { onDestroy, onMount } from "svelte";
  import { EditorState, Compartment, RangeSetBuilder, type Extension } from "@codemirror/state";
  import { EditorView, Decoration, ViewPlugin, keymap, lineNumbers, highlightActiveLine, highlightActiveLineGutter, drawSelection, type DecorationSet, type ViewUpdate } from "@codemirror/view";
  import { defaultKeymap, history, historyKeymap, indentWithTab, toggleComment } from "@codemirror/commands";
  import { search, searchKeymap, highlightSelectionMatches } from "@codemirror/search";
  import { indentUnit } from "@codemirror/language";
  import { languageForFile, tokenize, type Language } from "./syntax";
  import type { Doc, Workspace } from "./workspace.svelte";

  let { doc, ws, pane }: { doc: Doc; ws: Workspace; pane: "active" | "side" } = $props();

  let host: HTMLDivElement;
  let view: EditorView | undefined;
  const language: Language = languageForFile(doc.path);
  const fontCompartment = new Compartment();

  /** The indentation the file already uses: tabs, or the commonest step of leading spaces. */
  function detectIndent(text: string): string {
    let tabs = 0, spaced = 0;
    const steps = new Map<number, number>();
    let previous = 0;
    for (const line of text.split("\n").slice(0, 2000)) {
      if (line.startsWith("\t")) { tabs++; continue; }
      const m = /^( +)\S/.exec(line);
      const width = m ? m[1].length : line.trim() ? 0 : previous;
      if (m) spaced++;
      const step = Math.abs(width - previous);
      if (step === 2 || step === 4 || step === 8) steps.set(step, (steps.get(step) ?? 0) + 1);
      previous = width;
    }
    if (tabs > spaced) return "\t";
    const best = [...steps.entries()].sort((a, b) => b[1] - a[1])[0];
    return " ".repeat(best ? best[0] : language.indent);
  }

  const classes = Object.fromEntries(
    ["comment", "string", "number", "keyword", "type", "function", "constant", "tag", "attribute", "heading", "emphasis", "link"].map((t) => [t, Decoration.mark({ class: `t-${t}` })]),
  );

  const colouring = ViewPlugin.fromClass(
    class {
      decorations: DecorationSet;
      constructor(view: EditorView) { this.decorations = this.build(view); }
      update(u: ViewUpdate) { if (u.docChanged) this.decorations = this.build(u.view); }
      build(view: EditorView): DecorationSet {
        const builder = new RangeSetBuilder<Decoration>();
        const text = view.state.doc.toString();
        // Very large files stay plain, as typing in them would slow down.
        if (text.length > 2_000_000) return builder.finish();
        for (const span of tokenize(text, language)) {
          if (span.token !== "plain" && span.to > span.from) builder.add(span.from, span.to, classes[span.token]);
        }
        return builder.finish();
      }
    },
    { decorations: (v) => v.decorations },
  );

  function commentTokens(): Extension {
    const line = language.lineComments[0];
    const block = language.blockComments[0];
    const html = language.kind === "markup" || language.kind === "markdown" ? { open: "<!--", close: "-->" } : undefined;
    const tex = language.kind === "tex" ? "%" : undefined;
    return EditorState.languageData.of(() => [{ commentTokens: { line: line ?? tex, block: block ? { open: block[0], close: block[1] } : html } }]);
  }

  function fontTheme() {
    const s = ws.settings;
    const family = (s?.fontName ? `"${s.fontName}", ` : "") + "var(--code-font)";
    return EditorView.theme({
      "&": { fontSize: `${s?.fontSize ?? 13}px` },
      ".cm-content, .cm-gutters": { fontFamily: family },
      ".cm-gutters": { fontSize: `${Math.max((s?.fontSize ?? 13) - 2, 9)}px` },
    });
  }

  function create(): EditorView {
    const v = new EditorView({
      state: EditorState.create({
        doc: doc.text,
        extensions: [
          lineNumbers(),
          highlightActiveLineGutter(),
          highlightActiveLine(),
          drawSelection(),
          history(),
          search({ top: true }),
          highlightSelectionMatches(),
          indentUnit.of(detectIndent(doc.text)),
          EditorState.tabSize.of(4),
          commentTokens(),
          colouring,
          language.wraps ? EditorView.lineWrapping : [],
          fontCompartment.of(fontTheme()),
          keymap.of([{ key: "Mod-/", run: toggleComment }, ...searchKeymap, ...historyKeymap, indentWithTab, ...defaultKeymap]),
          EditorView.updateListener.of((u) => {
            if (u.docChanged) ws.edited(doc, u.state.doc.toString());
            if (u.focusChanged && u.view.hasFocus) {
              ws.focus = "editor";
              ws.focusedPane = doc.pane;
            }
          }),
        ],
      }),
    });
    seen.set(v, doc.revision);
    fonts.set(v, fontCompartment);
    return v;
  }

  onMount(() => {
    // One view per open file, made the first time it shows and put back each time after.
    doc.editor ??= create();
    view = doc.editor;
    host.appendChild(view.dom);
    view.requestMeasure();
    requestAnimationFrame(() => view && (view.scrollDOM.scrollTop = doc.scrollTop));
  });

  $effect(() => {
    doc.pane = pane;
  });

  // The text was replaced from outside (a reload): keep the caret where it was, as near as it can.
  $effect(() => {
    const revision = doc.revision;
    if (!view || revision === seen.get(view)) return;
    seen.set(view, revision);
    const head = Math.min(view.state.selection.main.head, doc.text.length);
    view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: doc.text }, selection: { anchor: head } });
  });

  $effect(() => {
    void ws.settings?.fontSize;
    void ws.settings?.fontName;
    const slot = view && fonts.get(view);
    if (slot) view?.dispatch({ effects: slot.reconfigure(fontTheme()) });
  });

  export function focus() {
    view?.focus();
  }

  // The view outlives this component: it's only taken off the page, and destroyed with its tab.
  onDestroy(() => {
    if (!view) return;
    doc.scrollTop = view.scrollDOM.scrollTop;
    view.dom.remove();
  });
</script>

<div class="editor" bind:this={host}></div>

<style>
  .editor { height: 100%; overflow: hidden; user-select: text; }
  .editor :global(.cm-editor) { height: 100%; background: var(--bg); color: var(--text); }
  .editor :global(.cm-editor.cm-focused) { outline: none; }
  .editor :global(.cm-scroller) { line-height: 1.5; }
  .editor :global(.cm-gutters) { background: var(--bg); border: 0; color: var(--tertiary); }
  .editor :global(.cm-lineNumbers .cm-gutterElement) { padding: 0 12px 0 16px; }
  .editor :global(.cm-activeLine), .editor :global(.cm-activeLineGutter) { background: var(--hover); }
  .editor :global(.cm-cursor) { border-left: 2px solid var(--accent); }
  .editor :global(.cm-selectionBackground), .editor :global(.cm-focused .cm-selectionBackground) { background: var(--selection) !important; }
  .editor :global(.cm-selectionMatch) { background: var(--plate); }
  .editor :global(.cm-panels) { background: var(--panel); color: var(--text); border-color: var(--border); }
  .editor :global(.cm-panels input), .editor :global(.cm-panels button) { font: inherit; }
  .editor :global(.cm-searchMatch) { background: color-mix(in srgb, var(--modified) 30%, transparent); }
  .editor :global(.cm-searchMatch-selected) { background: color-mix(in srgb, var(--modified) 55%, transparent); }
</style>
