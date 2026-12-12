import { describe, expect, it, vi } from "vitest";
import { createSandMotion, decodeSandFrame, type SandRequest } from "./sand-motion";
import { creditAmount, creditMotion, creditSources, sandCounts, todayCredit, type WorkBuddyCredits } from "./workbuddy";

const start = Date.parse("2026-12-12T00:00:00Z");
const openedAt = start + 100_000, now = openedAt + 10_000;
const before: WorkBuddyCredits = {
  remaining: 892, groups: [],
  sampledAtMs: openedAt - 4000, ledgerAsOfMs: openedAt - 3000,
  accountScope: "a", timeZone: "UTC", isCurrentDay: true, baselineAtMs: start, planType: "Pro",
  days: [{ date: "2026-12-12", startMs: start, amount: 108, coverage: "complete" }],
};
const after: WorkBuddyCredits = {
  ...before, remaining: 880.637, sampledAtMs: openedAt + 1000, ledgerAsOfMs: openedAt + 2000,
  days: [{ ...before.days[0], amount: 119.363 }],
};

describe("WorkBuddy balances and eligible transfers", () => {
  it("groups known product balances and keeps unclassified points neutral", () => {
    const rows = creditSources({ ...before, groups: [
      { name: "plan_base", remaining: 500, expiresAtMs: null, dateLabel: null },
      { name: "套餐基础积分", remaining: 60, expiresAtMs: null, dateLabel: null },
      { name: "addon", remaining: 110, expiresAtMs: null, dateLabel: null },
    ] });
    expect(rows.map(({ name, amount }) => [name, amount])).toEqual([["套餐基础积分", 560], ["购买积分", 110], ["未分类", 222]]);
    expect(rows[2].color).toEqual([153, 153, 153]);
    expect(creditSources({ ...before, groups: [{ name: "plan_base", remaining: 999, expiresAtMs: null, dateLabel: null }] })).toEqual([]);
    expect(creditAmount(0)).toBe("0");
    expect(creditAmount(null)).toBe("—");
  });
  it("reserves the full grain capacity using the reported remaining and charged ratio", () => {
    expect(sandCounts(before, now)).toEqual({ upperCount: 4808, lowerCount: 582 });
    const missing = { ...before, days: [{ ...before.days[0], amount: null, coverage: "unknown" as const }] };
    expect(sandCounts(missing, now)).toEqual({ upperCount: 5390, lowerCount: 0 });
    expect(sandCounts({ ...before, remaining: 0 }, now)).toEqual({ upperCount: 0, lowerCount: 5390 });
    expect(sandCounts({ ...before, remaining: 0, days: [] }, now)).toEqual({ upperCount: 0, lowerCount: 0 });
  });
  it("accepts only new drops matched to complete, advancing ledger observations", () => {
    expect(creditMotion(before, after, openedAt, now)).toBe("flow");
    expect(creditMotion(before, { ...after, ledgerAsOfMs: before.ledgerAsOfMs }, openedAt, now)).toBe("still");
    expect(creditMotion(before, { ...after, remaining: 878 }, openedAt, now)).toBe("still");
    expect(creditMotion(before, { ...after, days: [{ ...after.days[0], coverage: "partial" }] }, openedAt, now)).toBe("still");
    expect(creditMotion(before, { ...after, accountScope: "different" }, openedAt, now)).toBe("still");
    expect(creditMotion(before, { ...after, baselineAtMs: openedAt }, openedAt, now)).toBe("still");
    expect(creditMotion(before, { ...after, sampledAtMs: openedAt }, openedAt, now)).toBe("still");
    expect(todayCredit(after, now + 86_400_000)).toBeUndefined();
  });
  it("accepts balance or ledger first and suppresses mismatched charges", () => {
    expect(creditMotion(before, { ...after, days: before.days }, openedAt, now)).toBe("wait");
    expect(creditMotion(before, { ...after, remaining: before.remaining, sampledAtMs: before.sampledAtMs }, openedAt, now)).toBe("wait");
    expect(creditMotion(before, { ...after, remaining: 900 }, openedAt, now)).toBe("still");
  });
});

function buffer(active = false): ArrayBuffer {
  return Uint8Array.of(1, Number(active), 0, 0).buffer;
}

describe("sand frame protocol", () => {
  it("reads little-endian grain fields and rejects truncated data", () => {
    const payload = new ArrayBuffer(20);
    const data = new DataView(payload);
    data.setUint8(0, 1);
    data.setUint8(1, 1);
    data.setUint16(2, 1, true);
    data.setFloat32(4, 52, true);
    data.setFloat32(8, 64.5, true);
    data.setUint16(16, 501, true);
    data.setUint8(18, 1);
    const frame = decodeSandFrame(payload);
    expect(frame.active).toBe(true);
    expect(frame.count).toBe(1);
    expect(frame.grains.getFloat32(4, true)).toBe(64.5);
    expect(frame.grains.getUint16(12, true)).toBe(501);
    expect(() => decodeSandFrame(payload.slice(0, 17))).toThrow("长度");
    expect(() => decodeSandFrame(Uint8Array.of(0, 0, 0, 0).buffer)).toThrow("帧头");
  });
  it("serializes multiple taps and suppresses a retired session's late frame", async () => {
    const requests: SandRequest[] = [];
    const responses: Array<(value: ArrayBuffer) => void> = [];
    const render = vi.fn(), unavailable = vi.fn();
    const driver = createSandMotion(request => {
      requests.push(request);
      return new Promise(resolve => { responses.push(resolve); });
    }, render, unavailable);
    const amounts = { upperCount: 4808, lowerCount: 582 };
    driver.still(amounts);
    driver.tap();
    driver.tap();
    expect(requests.map(item => item.action)).toEqual(["still"]);
    responses.shift()!(buffer());
    await Promise.resolve();
    expect(requests.map(item => item.action)).toEqual(["still", "tap"]);
    responses.shift()!(buffer());
    await Promise.resolve();
    expect(requests.map(item => item.action)).toEqual(["still", "tap", "tap"]);
    driver.release();
    driver.still(amounts);
    responses.shift()!(buffer(true));
    await Promise.resolve();
    expect(requests.map(item => item.action)).toEqual(["still", "tap", "tap", "close"]);
    responses.shift()!(new ArrayBuffer(0));
    await Promise.resolve();
    expect(requests[4].action).toBe("still");
    expect(requests[4].sessionId).not.toBe(requests[0].sessionId);
    expect(render).toHaveBeenCalledTimes(2);
    responses.shift()!(buffer());
    await Promise.resolve();
    expect(render).toHaveBeenCalledTimes(3);
    expect(unavailable).not.toHaveBeenCalled();
  });
});
