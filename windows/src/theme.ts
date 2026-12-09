// Light, dark, or the system's: set on the document so the CSS variables follow.
export function applyAppearance(appearance: string | undefined) {
  const root = document.documentElement;
  if (appearance === "light" || appearance === "dark") root.dataset.theme = appearance;
  else delete root.dataset.theme;
}
