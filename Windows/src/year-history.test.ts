import { describe, expect, it } from "vitest";
import { zeroTokens, type Dashboard, type Snapshot } from "./model";
import { yearHistoryDelay, yearHistoryKey, yearHistoryLifetimeMs } from "./year-history";

const now = Date.parse("2026-12-12T23:58:00Z");
const totals = { tokens: zeroTokens(), costUsd: 0, sessionCount: 0, requestCount: 0 };
const fixture: Snapshot = {
  schemaVersion: 11, timezone: "UTC", generatedAtMs: now, today: totals, sessions: [],
  days: [{ ...totals, date: "2026-12-12", models: [] }],
};
const key = (snapshot: Snapshot, timezone = "UTC", timestamp = now) => yearHistoryKey(
  { snapshot, settings: { statisticsTimeZone: "utc" } } as Dashboard, timezone, timestamp);

describe("annual history invalidation", () => {
  it("ignores new scan timestamps and expires at five minutes", () => {
    const first = key(fixture);
    const polled = key({ ...fixture, generatedAtMs: now + 3_000 });
    expect(first).toEqual(polled);
    const cached = { ...first, checkedAt: now, snapshot: fixture };
    expect(yearHistoryDelay(polled, cached, now + 3_000)).toBe(yearHistoryLifetimeMs - 3_000);
    expect(yearHistoryDelay(polled, cached, now + yearHistoryLifetimeMs)).toBe(0);
  });
  it("coalesces active-day updates without freezing the full statistics day", () => {
    const first = key(fixture);
    const updated = key({ ...fixture, today: { ...totals, requestCount: 1 } });
    const cached = { ...first, checkedAt: now, snapshot: fixture };
    expect(first.scope).toBe(updated.scope);
    expect(first.activity).not.toBe(updated.activity);
    expect(yearHistoryDelay(updated, cached, now + 1_000)).toBeGreaterThan(0);
    expect(yearHistoryDelay(updated, cached, now + 20_000)).toBe(0);
  });
  it("loads changed timezones, statistical dates, and pricing as independent scopes", () => {
    const first = key(fixture);
    const changed = key(fixture, "UTC", now + 5 * 60_000);
    const local = key(fixture, "Asia/Shanghai");
    const priced = yearHistoryKey({ snapshot: fixture, settings: { statisticsTimeZone: "utc", customPricing: [{ id: "change" }] } } as Dashboard, "UTC", now);
    const cached = { ...first, checkedAt: now, snapshot: fixture };
    for (const next of [changed, local, priced]) expect(yearHistoryDelay(next, cached, now)).toBe(0);
  });
});
