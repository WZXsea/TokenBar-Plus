import { describe, expect, it } from "vitest";
import { historyBars, historyModels } from "./history";
import { zeroTokens, type Day } from "./model";

function day(date: string, a: number, b: number, other = 0): Day {
  const tokens = (output: number) => ({ ...zeroTokens(), output });
  return { date, tokens: tokens(a + b + other), costUsd: 0, sessionCount: 1, requestCount: 2,
    models: [ {platform: "codex", model: "A", tokens: tokens(a), costUsd: 0},
      {platform: "codex", model: "B", tokens: tokens(b), costUsd: 0} ] };
}

describe("history chart model totals", () => {
  const days = [day("2025-12-12", 1, 2), day("2026-01-03", 10, 30), day("2026-01-07", 11, 29, 2), day("2026-12-02", 2, 5)];
  it("stacks model data, preserving the unassigned part of the reported total", () => {
    expect(historyModels(historyBars(days, 7))).toEqual([["B", 66], ["A", 24], ["未分类", 2]]);
  });
  it("keeps 12 calendar months, with aligned zero months and grouped totals", () => {
    const bars = historyBars(days, 12, "2026-12-12");
    expect(bars).toHaveLength(12);
    expect(bars[0].label).toBe("2026-01");
    expect(bars[0].models.get("A")).toBe(21);
    expect(bars[0].requestCount).toBe(4);
    expect(bars[1].models.size).toBe(0);
    expect(bars.at(-1)?.label).toBe("2026-12");
    expect(historyModels(bars)).toEqual([["B", 64], ["A", 23], ["未分类", 2]]);
  });
});
