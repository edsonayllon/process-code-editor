<script lang="ts">
  // One pane of the content: a file's editor, its preview, or both side by side.
  import Editor from "./Editor.svelte";
  import Preview from "./Preview.svelte";
  import { hasPreview, type Doc, type Workspace } from "./workspace.svelte";

  let { doc, ws, pane }: { doc: Doc; ws: Workspace; pane: "active" | "side" } = $props();
  const previewable = hasPreview(doc.path);
</script>

<div class="pane">
  {#if doc.changedOnDisk}
    <div class="notice">
      <span>“{doc.name}” changed on disk since your unsaved changes.</span>
      <button class="button" onclick={() => ws.keepMine(doc)}>Keep Mine</button>
      <button class="button" onclick={() => ws.reload(doc)}>Reload</button>
    </div>
  {/if}
  {#if doc.error}
    <div class="error"><p>{doc.error}</p></div>
  {:else if doc.kind !== "text"}
    <Preview {doc} {ws} />
  {:else}
    <div class="body" class:split={previewable && doc.view === "split"}>
      {#if !previewable || doc.view !== "preview"}
        <div class="half"><Editor {doc} {ws} {pane} /></div>
      {/if}
      {#if previewable && doc.view !== "source"}
        <div class="half preview"><Preview {doc} {ws} /></div>
      {/if}
    </div>
  {/if}
</div>

<style>
  .pane { height: 100%; display: flex; flex-direction: column; min-width: 0; }
  .notice { display: flex; align-items: center; gap: 8px; padding: 6px 12px; background: color-mix(in srgb, var(--modified) 14%, var(--bg)); border-bottom: 1px solid var(--border); }
  .notice span { flex: 1; }
  .error { flex: 1; display: flex; align-items: center; justify-content: center; color: var(--secondary); }
  .body { flex: 1; min-height: 0; display: flex; }
  .half { flex: 1; min-width: 0; height: 100%; }
  .split .preview { border-left: 1px solid var(--border); }
</style>
