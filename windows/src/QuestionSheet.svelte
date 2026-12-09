<script lang="ts">
  import { questions } from "./questions.svelte";

  let text = $state("");
  let field: HTMLInputElement | undefined = $state();
  let first: HTMLButtonElement | undefined = $state();

  $effect(() => {
    const q = questions.current;
    if (!q) return;
    text = q.field?.value ?? "";
    queueMicrotask(() => (field ?? first)?.focus());
  });

  function answer(button?: string) {
    const q = questions.current;
    if (!q) return;
    questions.current = null;
    q.resolve({ button, text: q.field ? text : undefined });
  }

  function keydown(e: KeyboardEvent) {
    if (e.key === "Escape") { e.preventDefault(); answer(undefined); }
    if (e.key === "Enter" && questions.current?.field) { e.preventDefault(); answer(questions.current.buttons[0]); }
  }
</script>

{#if questions.current}
  {@const q = questions.current}
  <!-- svelte-ignore a11y_no_static_element_interactions -->
  <div class="scrim" onkeydown={keydown}>
    <div class="sheet" role="dialog" aria-modal="true" aria-label={q.title}>
      <h2>{q.title}</h2>
      {#if q.message}{#each q.message.split("\n\n") as para}<p>{para}</p>{/each}{/if}
      {#if q.field}
        <input bind:this={field} bind:value={text} placeholder={q.field.placeholder} spellcheck="false" />
      {/if}
      <div class="buttons">
        {#each q.buttons as b, i}
          {#if i === 0}
            <button bind:this={first} class="button" class:primary={b !== q.destructive} class:destructive={b === q.destructive} onclick={() => answer(b)}>{b}</button>
          {:else}
            <button class="button" class:destructive={b === q.destructive} onclick={() => answer(b)}>{b}</button>
          {/if}
        {/each}
      </div>
    </div>
  </div>
{/if}

<style>
  .scrim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.28); display: flex; align-items: flex-start; justify-content: center; padding-top: 12vh; z-index: 100; }
  .sheet { width: min(460px, calc(100vw - 32px)); background: var(--bg); border: 1px solid var(--border); border-radius: 12px; padding: 20px; box-shadow: 0 16px 48px rgba(0, 0, 0, 0.28); user-select: text; }
  h2 { margin: 0 0 8px; font-size: 15px; font-weight: 600; }
  p { margin: 0 0 10px; color: var(--secondary); white-space: pre-wrap; overflow-wrap: anywhere; }
  input { width: 100%; margin: 4px 0 12px; }
  .buttons { display: flex; justify-content: flex-end; gap: 8px; margin-top: 8px; }
  .destructive { background: var(--deleted); border-color: var(--deleted); color: #fff; }
</style>
