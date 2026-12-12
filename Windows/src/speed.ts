import type { SpeedPoint, SpeedReport, SpeedScope } from "./model";

export function modelColor(model: string): string {
  if (!model) return "var(--accent)";
  // Derive hue from the same 64-bit UTF-8 hash as the macOS chart.
  let hash = 5381n;
  for (const byte of new TextEncoder().encode(model)) {
    hash = BigInt.asUintN(64, (hash * 33n) ^ BigInt(byte));
  }
  const original = "hsl(" + Number(hash % 997n) * 360 / 997 + " 56.25% 48.64%)";
  const theme = "var(--model-tone-" + Number(hash % 8n) + ", " + original + ")";
  return "color-mix(in srgb, " + theme + " 76%, " + original + ")";
}

export function speedSeriesColors(models: readonly string[]): Map<string, string> {
  const ordered = [...new Set(models)].sort();
  return new Map(ordered.map((name, index) => {
    const hue = (index * 137.508 + 198) % 360;
    const fallback = ordered.length === 1 ? "var(--accent)" : "hsl(" + hue.toFixed(3) + " 72% 53%)";
    return [name, "var(--speed-series-" + index + ", " + fallback + ")"];
  }));
}

export const speedIdleAfterMs = 60_000;

export function speedTone(point: SpeedPoint | null, lastMain: SpeedPoint | null, now: number): "idle" | "slow" | "active" {
  if (!point || !lastMain || lastMain.endedAtMs > now || lastMain.endedAtMs + speedIdleAfterMs <= now) return "idle";
  return point.tokensPerSecond < 20 ? "slow" : "active";
}

export function speedValue(value: number | null | undefined, compact = true): string {
  if (value == null || !Number.isFinite(value) || value < 0) return "—";
  if (compact && value >= 1_000_000) return (value / 1_000_000).toFixed(1) + "M";
  if (compact && value >= 1_000) return (value / 1_000).toFixed(1) + "K";
  if (compact && value >= 100) return value.toFixed(0);
  if (value > 0 && value < 0.01) return "<0.01";
  return value.toLocaleString("zh-CN", { useGrouping: !compact, maximumFractionDigits: 2 });
}

export function speedSelection(report: SpeedReport | undefined, scope: SpeedScope, selectedModel: string | null) {
  const series = report?.[scope];
  const points = series?.points ?? [];
  const models = [...new Set(points.map(point => point.model))].sort();
  if (selectedModel !== null && !models.includes(selectedModel)) selectedModel = null;
  const selected = selectedModel === null ? points : points.filter(point => point.model === selectedModel);
  const latest = selectedModel === null ? series?.latest : selected.at(-1);
  const totals = selected.reduce(([tokens, ms], point) => [tokens + point.outputTokens, ms + point.durationMs], [0, 0]);
  return {
    models, selectedModel, points: selected, latest: latest ?? null,
    average: selectedModel === null ? series?.averageTokensPerSecond ?? null : totals[1] > 0 ? totals[0] * 1000 / totals[1] : null,
  };
}

function median(values: number[]): number {
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : sorted[middle - 1] / 2 + sorted[middle] / 2;
}

function niceMaximum(peak: number): number {
  if (peak <= 0) return 1;
  const magnitude = 10 ** Math.floor(Math.log10(peak));
  return [1, 1.25, 1.5, 2, 2.5, 3, 4, 5, 7.5, 10]
    .map(multiplier => multiplier * magnitude).find(bound => bound >= peak) ?? peak;
}

export function speedChartScale(points: SpeedPoint[]) {
  const models = new Map<string, number[]>();
  points.forEach((point, index) => {
    if (!Number.isFinite(point.tokensPerSecond) || point.tokensPerSecond <= 0) return;
    const group = models.get(point.model) ?? [];
    group.push(index);
    models.set(point.model, group);
  });
  const groups = [...models.values()];
  const rates = (indices: number[]) => indices.map(index => points[index].tokensPerSecond);
  const outliers = new Set<number>();
  function markAbove(group: number[], ceiling: number) {
    for (const index of group) if (points[index].tokensPerSecond > ceiling) outliers.add(index);
  }
  for (const group of groups) {
    if (group.length === 2) markAbove(group, Math.min(...rates(group)) * 10);
    if (group.length >= 3) {
      const values = rates(group);
      const baseline = median(values);
      const deviation = median(values.map(value => Math.abs(value - baseline)));
      markAbove(group, Math.max(4 * baseline, baseline + 6 * deviation));
    }
  }
  const established = rates(groups.filter(group => group.length >= 3).flat().filter(index => !outliers.has(index)));
  if (established.length >= 3) {
    const ceiling = median(established) * 10;
    for (const group of groups) if (group.length === 1) markAbove(group, ceiling);
  }
  const maximum = niceMaximum(Math.max(0, ...rates(groups.flat().filter(index => !outliers.has(index)))));
  const overflow = new Set(groups.flat().filter(index => points[index].tokensPerSecond > maximum));
  return { maximum, overflow };
}

export interface PlotPoint { x: number; y: number }

export function speedSteps(points: PlotPoint[]): string {
  const [first, ...rest] = points;
  return first ? "M" + first.x + " " + first.y + rest.map(point => " H" + point.x + " V" + point.y).join("") : "";
}

export function speedPath(points: PlotPoint[]): string {
  if (!points.length) return "";
  const slopes = points.slice(1).map((point, index) => {
    const previous = points[index];
    return point.x > previous.x ? (point.y - previous.y) / (point.x - previous.x) : 0;
  });
  const tangents = points.map((_, index) => {
    if (index === 0) return slopes[0];
    if (index === points.length - 1) return slopes.at(-1)!;
    const a = slopes[index - 1], b = slopes[index];
    return a * b > 0 ? Math.sign(a) * Math.min(Math.abs(a), Math.abs(b)) : 0;
  });
  let path = "M" + points[0].x + " " + points[0].y;
  points.slice(1).forEach((point, index) => {
    const previous = points[index];
    const third = (point.x - previous.x) / 3;
    const low = Math.min(previous.y, point.y), high = Math.max(previous.y, point.y);
    const clamp = (y: number) => Math.max(low, Math.min(high, y));
    path += " C" + (previous.x + third) + " " + clamp(previous.y + tangents[index] * third)
      + " " + (point.x - third) + " " + clamp(point.y - tangents[index + 1] * third)
      + " " + point.x + " " + point.y;
  });
  return path;
}
