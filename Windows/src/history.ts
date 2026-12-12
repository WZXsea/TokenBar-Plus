import { tokenTotal, type Day } from "./model";

export type HistoryRange = 7 | 30 | 12;
export const uncategorizedModel = "未分类";

export interface HistoryBar {
  label: string;
  requestCount: number;
  models: Map<string, number>;
}

export function historyBars(days: Day[], range: HistoryRange, latestDate?: string): HistoryBar[] {
  const dates = [...days].sort((a, b) => a.date.localeCompare(b.date));
  const grouped = new Map<string, HistoryBar>();
  if (range === 12) {
    const last = latestDate ?? dates.at(-1)?.date;
    if (!last) return [];
    const [year, month] = last.split("-").map(Number);
    for (let offset = 11; offset >= 0; offset--) {
      const label = new Date(Date.UTC(year, month - 1 - offset, 1)).toISOString().slice(0, 7);
      grouped.set(label, { label, requestCount: 0, models: new Map() });
    }
  }
  for (const day of range === 12 ? dates : dates.slice(-range)) {
    const label = range === 12 ? day.date.slice(0, 7) : day.date;
    const bar = grouped.get(label) ?? { label, requestCount: 0, models: new Map<string, number>() };
    if (range === 12 && !grouped.has(label)) continue;
    bar.requestCount += day.requestCount;
    let assigned = 0;
    for (const row of day.models ?? []) {
      const count = tokenTotal(row.tokens);
      const name = row.model || uncategorizedModel;
      bar.models.set(name, (bar.models.get(name) ?? 0) + count);
      assigned += count;
    }
    const unassigned = tokenTotal(day.tokens) - assigned;
    if (unassigned > 0) bar.models.set(uncategorizedModel, (bar.models.get(uncategorizedModel) ?? 0) + unassigned);
    grouped.set(label, bar);
  }
  return [...grouped.values()];
}

export function historyModels(bars: HistoryBar[]): Array<[string, number]> {
  const counts = new Map<string, number>();
  for (const bar of bars) {
    for (const [model, count] of bar.models) counts.set(model, (counts.get(model) ?? 0) + count);
  }
  return [...counts.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
}
