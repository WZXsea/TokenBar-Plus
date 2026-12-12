import { describe, expect, it } from "vitest";
import type { SpeedPoint, SpeedReport } from "./model";
import { modelColor, speedChartScale, speedPath, speedSelection, speedSeriesColors, speedTone, speedValue } from "./speed";

const point = (endedAtMs: number, model: string, tokensPerSecond: number, durationMs = 1000, isSubagent = false): SpeedPoint => ({
  endedAtMs, model, tokensPerSecond, durationMs, outputTokens: tokensPerSecond * durationMs / 1000, isSubagent,
});

describe("speed panel data", () => {
  const alpha = point(1000, "Alpha", 30);
  const beta = point(2000, "Beta", 60);
  const slowerAlpha = point(4000, "Alpha", 10, 3000);
  const sub = point(5000, "Alpha", 400, 1000, true);
  const report: SpeedReport = {
    main: { points: [alpha, beta, slowerAlpha], latest: slowerAlpha, averageTokensPerSecond: 24 },
    subagents: { points: [sub], latest: sub, averageTokensPerSecond: 400 },
    all: { points: [alpha, beta, slowerAlpha, sub], latest: sub, averageTokensPerSecond: 520 / 6 },
    todayTokensPerSecond: 90,
  };
  it("filters within each role and weights model rates by generation time", () => {
    expect(speedSelection(report, "main", "Alpha")).toEqual({
      models: ["Alpha", "Beta"], selectedModel: "Alpha", points: [alpha, slowerAlpha], latest: slowerAlpha, average: 15,
    });
    expect(speedSelection(report, "subagents", "Beta").latest).toBe(sub);
    expect(speedSelection(report, "all", "Alpha").points).toEqual([alpha, slowerAlpha, sub]);
    expect(speedSelection(undefined, "main", "Alpha")).toEqual({
      models: [], selectedModel: null, points: [], latest: null, average: null,
    });
  });
  it("uses main samples to determine activity and preserves the threshold and zero values", () => {
    expect(speedTone(slowerAlpha, slowerAlpha, 63_999)).toBe("slow");
    expect(speedTone(slowerAlpha, slowerAlpha, 64_000)).toBe("idle");
    expect(speedTone(sub, null, 5100)).toBe("idle");
    expect(speedTone(sub, slowerAlpha, 3999)).toBe("idle");
    expect(speedTone(point(4000, "A", 20), slowerAlpha, 4000)).toBe("active");
    expect(speedValue(0)).toBe("0");
    expect(speedValue(null)).toBe("—");
  });
  it("uses fixed model colors and preserves an outlier's measured value", () => {
    const spike = point(4, "Alpha", 1700);
    const rows = [alpha, slowerAlpha, spike, point(5, "Beta", 110), point(6, "Beta", 120)];
    const scale = speedChartScale(rows);
    expect(scale.maximum).toBe(125);
    expect([...scale.overflow]).toEqual([2]);
    expect(spike.tokensPerSecond).toBe(1700);
    expect(modelColor("Alpha")).toBe(modelColor("Alpha"));
    expect(modelColor("Alpha")).not.toBe(modelColor("Beta"));
    expect(speedChartScale([]).maximum).toBe(1);
  });
  it("draws model paths through recorded extrema and supports coincident timestamps", () => {
    expect(speedPath([{ x: 0, y: 0 }, { x: 0, y: 8 }, { x: 3, y: 3 }]))
      .toBe("M0 0 C0 0 0 8 0 8 C1 8 2 4.666666666666667 3 3");
  });
});
it("uses the main skin line for one model and unique slots for simultaneous series", () => {
  expect(speedSeriesColors(["Alpha"]).get("Alpha")).toBe("var(--speed-series-0, var(--accent))");
  const models = Array.from({ length: 35 }, (_, index) => "Model " + index);
  const colors = speedSeriesColors([...models, models[0]]);
  expect(colors.size).toBe(models.length);
  expect(new Set(colors.values()).size).toBe(models.length);
  expect(new Set([...colors.values()].map(color => color.split(", ")[1])).size).toBe(models.length);
  expect(colors).toEqual(speedSeriesColors(models.reverse()));
});
