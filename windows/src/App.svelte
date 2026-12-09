<script lang="ts">
  // Each window is a folder's workspace or the projects list, chosen by its address.
  import QuestionSheet from "./QuestionSheet.svelte";
  import ProjectsView from "./ProjectsView.svelte";
  import WorkspaceView from "./WorkspaceView.svelte";

  const params = new URLSearchParams(location.search);
  const root = params.get("root");
  import { api } from "./api";
  api.trace(`view=${params.get("view")} root=${root}`);
  // The page's own context menu (Reload, Inspect) would only get in the way.
  document.addEventListener("contextmenu", (e) => {
    if (!(e.target as HTMLElement).closest("input, textarea, .cm-content, .markdown")) e.preventDefault();
  });
</script>

{#if params.get("view") === "workspace" && root}
  <WorkspaceView {root} />
{:else}
  <ProjectsView />
{/if}
<QuestionSheet />
