<script lang="ts">
  // Previews: Markdown as GitHub renders it, images, PDFs, video and audio.
  import { convertFileSrc } from "@tauri-apps/api/core";
  import { api, join } from "./api";
  import { languageForFence, tokenize } from "./syntax";
  import { isTeX, type Doc, type Workspace } from "./workspace.svelte";

  let { doc, ws }: { doc: Doc; ws: Workspace } = $props();

  let html = $state("");
  let article: HTMLElement | undefined = $state();
  let timer = 0;
  const folder = doc.path.replace(/[\\/][^\\/]*$/, "");

  function escapeHtml(s: string) {
    return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }

  /** Relative images load from the file's folder; fenced code is coloured like the editor. */
  function finish(raw: string): string {
    const page = new DOMParser().parseFromString(raw, "text/html");
    for (const img of page.querySelectorAll("img")) {
      const src = img.getAttribute("src") ?? "";
      if (src && !/^[a-z]+:/i.test(src) && !src.startsWith("//")) img.src = convertFileSrc(join(folder, decodeURI(src)));
    }
    for (const code of page.querySelectorAll("pre > code")) {
      const fence = [...code.classList].find((c) => c.startsWith("language-"))?.slice(9);
      const language = fence ? languageForFence(fence) : undefined;
      if (!language) continue;
      const text = code.textContent ?? "";
      let out = "", at = 0;
      for (const s of tokenize(text, language)) {
        out += escapeHtml(text.slice(at, s.from)) + `<span class="t-${s.token}">${escapeHtml(text.slice(s.from, s.to))}</span>`;
        at = s.to;
      }
      code.innerHTML = out + escapeHtml(text.slice(at));
    }
    return page.body.innerHTML;
  }

  $effect(() => {
    if (doc.kind !== "text" || isTeX(doc.path)) return;
    const text = doc.text;
    clearTimeout(timer);
    timer = window.setTimeout(async () => (html = finish(await api.markdown(text))), html ? 150 : 0);
  });

  function click(e: MouseEvent) {
    const a = (e.target as HTMLElement).closest("a");
    if (!a) return;
    e.preventDefault();
    const href = a.getAttribute("href") ?? "";
    if (/^https?:/i.test(href)) api.openUrl(href);
    else if (href.startsWith("#")) article?.querySelector(`[id="${CSS.escape(decodeURIComponent(href.slice(1)))}"]`)?.scrollIntoView();
    else if (href && !/^[a-z]+:/i.test(href)) ws.open(join(folder, decodeURI(href.split("#")[0])));
  }

  /** A video rendered again shows again at the same place. */
  function keepPlace(video: HTMLVideoElement) {
    doc.video = video;
    const back = () => {
      if (doc.videoTime) video.currentTime = Math.min(doc.videoTime, video.duration || doc.videoTime);
    };
    const note = () => (doc.videoTime = video.currentTime);
    video.addEventListener("loadedmetadata", back);
    video.addEventListener("timeupdate", note);
    return {
      destroy() {
        video.removeEventListener("loadedmetadata", back);
        video.removeEventListener("timeupdate", note);
        if (doc.video === video) doc.video = null;
      },
    };
  }

  const src = $derived(convertFileSrc(doc.path) + `?v=${doc.mediaRevision}`);
  const pdfSrc = $derived(doc.pdf ? convertFileSrc(doc.pdf) + `?v=${doc.mediaRevision}` : null);
</script>

{#if isTeX(doc.path)}
  {#if pdfSrc}
    {#key pdfSrc}<iframe class="pdf" src={pdfSrc} title={doc.name}></iframe>{/key}
  {:else}
    <div class="media"><p class="note">{doc.building ? "Building…" : "Save to build the PDF."}</p></div>
  {/if}
{:else if doc.kind === "image"}
  <div class="media checker"><img {src} alt={doc.name} /></div>
{:else if doc.kind === "pdf"}
  <iframe class="pdf" {src} title={doc.name}></iframe>
{:else if doc.kind === "video"}
  <div class="media">
    {#key doc.mediaRevision}
      <!-- svelte-ignore a11y_media_has_caption -->
      <video {src} controls use:keepPlace></video>
    {/key}
  </div>
{:else if doc.kind === "audio"}
  <div class="media"><audio {src} controls></audio></div>
{:else}
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
  <article class="markdown" bind:this={article} onclick={click}>{@html html}</article>
{/if}

<style>
  .media { height: 100%; display: flex; align-items: center; justify-content: center; padding: 16px; background: var(--panel); }
  .media img, .media video { max-width: 100%; max-height: 100%; object-fit: contain; }
  .checker { background-image: conic-gradient(var(--panel) 25%, var(--bg) 0 50%, var(--panel) 0 75%, var(--bg) 0); background-size: 16px 16px; }
  .note { color: var(--tertiary); }
  .pdf { width: 100%; height: 100%; border: 0; background: var(--panel); }
  .markdown { height: 100%; overflow: auto; padding: 24px max(32px, calc((100% - 860px) / 2)); user-select: text; font-size: 15px; line-height: 1.6; }
  .markdown :global(h1), .markdown :global(h2) { border-bottom: 1px solid var(--border); padding-bottom: 0.3em; }
  .markdown :global(h1) { font-size: 2em; margin: 0.67em 0; }
  .markdown :global(h2) { font-size: 1.5em; margin-top: 1.5em; }
  .markdown :global(a) { color: var(--accent); text-decoration: none; }
  .markdown :global(a:hover) { text-decoration: underline; }
  .markdown :global(code) { font-family: var(--code-font); font-size: 0.85em; background: var(--panel); padding: 0.2em 0.4em; border-radius: var(--small-radius); }
  .markdown :global(pre) { background: var(--panel); padding: 16px; border-radius: var(--radius); overflow: auto; }
  .markdown :global(pre code) { background: none; padding: 0; font-size: 0.85em; }
  .markdown :global(blockquote) { margin: 0; padding: 0 1em; color: var(--secondary); border-left: 4px solid var(--border); }
  .markdown :global(table) { border-collapse: collapse; display: block; overflow: auto; }
  .markdown :global(th), .markdown :global(td) { border: 1px solid var(--border); padding: 6px 13px; }
  .markdown :global(tr:nth-child(2n)) { background: var(--panel); }
  .markdown :global(img) { max-width: 100%; }
  .markdown :global(hr) { border: 0; height: 1px; background: var(--border); }
  .markdown :global(li.task-list-item) { list-style: none; }
  .markdown :global(input[type="checkbox"]) { margin: 0 0.4em 0 -1.3em; }
</style>
