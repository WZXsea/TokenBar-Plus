import { el } from "./dom";

export function organizeSettings(form: HTMLFormElement, sectionOpen: Map<string, boolean>) {
  const desktop = matchMedia("(min-width: 620px)");
  const search = el("input", "settings-search");
  search.type = "search";
  search.placeholder = "搜索设置";
  search.setAttribute("aria-label", "搜索设置");
  search.addEventListener("keydown", event => {
    if (event.key !== "Enter") return;
    event.preventDefault();
    pages.querySelector<HTMLElement>("details:not([hidden]) summary")?.focus();
  });

  const sidebar = el("aside", "settings-sidebar");
  const navigation = el("nav");
  navigation.setAttribute("aria-label", "设置分类");
  sidebar.append(search, navigation);
  const pages = el("div", "settings-pages");
  const groups = Array.from(form.querySelectorAll<HTMLDetailsElement>("details.settings-group")).map(details => {
    const key = details.dataset.category!;
    const summary = details.querySelector("summary")!;
    const title = summary.textContent ?? "";
    const shortcut = el("button", "settings-category", title);
    shortcut.type = "button";
    shortcut.setAttribute("aria-controls", details.id);
    shortcut.addEventListener("click", () => {
      selected = key;
      update();
      form.closest("main")?.scrollTo(0, 0);
    });
    summary.addEventListener("click", event => { if (desktop.matches) event.preventDefault(); });
    details.addEventListener("toggle", () => {
      if (!desktop.matches) sectionOpen.set(key, details.open);
    });
    if (!sectionOpen.has(key)) sectionOpen.set(key, details.open);
    navigation.append(shortcut);
    pages.append(details);
    return { key, details, summary, shortcut, text: (details.textContent ?? "").toLocaleLowerCase() };
  });
  const noResults = el("p", "muted settings-no-results", "没有匹配的设置");
  noResults.setAttribute("role", "status");
  pages.append(noResults);
  form.prepend(sidebar, pages);
  let selected = "settings-appearance";
  let wasDesktop = false;

  function update() {
    const wide = desktop.matches;
    const terms = search.value.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean);
    const matching = groups.filter(group => terms.every(term => group.text.includes(term)));
    const active = matching.find(group => group.key === selected) ?? matching[0];
    noResults.hidden = matching.length > 0;
    for (const group of groups) {
      const current = group === active;
      group.shortcut.hidden = !matching.includes(group);
      if (current) group.shortcut.setAttribute("aria-current", "true");
      else group.shortcut.removeAttribute("aria-current");
      group.details.hidden = !matching.includes(group) || (wide && !current);
      group.summary.tabIndex = wide ? -1 : 0;
      if (wide && current) group.details.open = true;
      else if (wasDesktop && !wide) group.details.open = sectionOpen.get(group.key) ?? false;
    }
    wasDesktop = wide;
  }
  search.addEventListener("input", update);
  update();

  return {
    update,
    reveal(details: HTMLDetailsElement) {
      search.value = "";
      selected = details.dataset.category ?? selected;
      update();
      details.open = true;
    },
  };
}
