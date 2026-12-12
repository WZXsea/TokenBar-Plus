import { el } from "./dom";
import { defaultSections, sectionNames, type DashboardSection } from "./model";

export function sectionEditor(current: DashboardSection[]) {
  const enabled = new Set(current);
  const order = [...enabled, ...defaultSections.filter(section => !enabled.has(section))];
  const list = el("ol", "section-editor");
  const rows = new Map<DashboardSection, HTMLLIElement>();
  function reposition(section: DashboardSection, delta: number) {
    const index = order.indexOf(section);
    const target = index + delta;
    if (target < 0 || target >= order.length) return;
    [order[index], order[target]] = [order[target], order[index]];
    render();
    rows.get(section)?.querySelector<HTMLButtonElement>(delta < 0 ? ".move-up" : ".move-down")?.focus();
  }
  function moveControl(section: DashboardSection, delta: number) {
    const upward = delta < 0;
    const control = el("button", upward ? "move-up" : "move-down", upward ? "↑" : "↓");
    control.type = "button";
    control.setAttribute("aria-label", (upward ? "上移 " : "下移 ") + sectionNames[section]);
    control.addEventListener("click", () => reposition(section, delta));
    return control;
  }
  for (const section of order) {
    const row = el("li");
    const label = el("label");
    const check = el("input");
    check.type = "checkbox";
    check.checked = enabled.has(section);
    check.addEventListener("change", () => {
      if (check.checked) enabled.add(section);
      else enabled.delete(section);
    });
    label.append(check, el("span", "", sectionNames[section]));
    row.append(label, moveControl(section, -1), moveControl(section, 1));
    row.addEventListener("keydown", event => {
      if (!event.altKey || event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
      event.preventDefault();
      reposition(section, event.key === "ArrowUp" ? -1 : 1);
    });
    rows.set(section, row);
  }
  function render() {
    order.forEach((section, index) => {
      const row = rows.get(section)!;
      const [up, down] = row.querySelectorAll("button");
      up.disabled = index === 0;
      down.disabled = index === order.length - 1;
      if (list.children[index] !== row) list.insertBefore(row, list.children[index] ?? null);
    });
  }
  render();
  return { list, sections: () => order.filter(section => enabled.has(section)) };
}
