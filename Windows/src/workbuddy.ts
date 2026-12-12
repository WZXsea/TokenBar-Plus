import { dateKey } from "./model";

export interface CreditGroup {
  name: string; remaining: number; expiresAtMs: number | null; dateLabel: string | null;
}
export interface CreditDay {
  date: string; startMs: number; amount: number | null; coverage: "complete" | "partial" | "unknown";
}
export interface WorkBuddyCredits {
  remaining: number; groups: CreditGroup[]; sampledAtMs: number; ledgerAsOfMs: number | null;
  accountScope: string; days: CreditDay[]; planType: string | null; baselineAtMs: number; isCurrentDay: boolean; timeZone: string;
}
export interface SandCounts { upperCount: number; lowerCount: number }
export type Rgb = readonly [number, number, number];
export interface CreditSource { name: string; label: string; amount: number; fraction: number; color: Rgb }
export const grainCapacity = 5390;

const sources = [
  ["plan_base", "套餐基础积分", "套餐基础", [216, 162, 89]],
  ["plan_bonus", "套餐赠送积分", "套餐赠送", [199, 116, 80]],
  ["benefit", "平台奖励积分", "奖励", [120, 179, 160]],
  ["addon", "购买积分", "购买", [175, 155, 198]],
  ["model_exclusive", "模型专属积分", "模型专属", [104, 157, 194]],
] as const;
const unclassified = "未分类";

function knownSource(name: string) {
  return sources.find(([key, label]) => key === name || label === name);
}
export function creditGroupName(name: string): string {
  return knownSource(name.trim())?.[1] ?? (name.trim() || unclassified);
}

export function creditColor(name: string): Rgb {
  const named = knownSource(name);
  if (named) return named[3];
  if (name === unclassified) return [153, 153, 153];
  let seed = 2166136261;
  for (const byte of new TextEncoder().encode(name)) seed = Math.imul(seed ^ byte, 16777619) >>> 0;
  const c = .76 * .38, hue = seed % 360 / 60, x = c * (1 - Math.abs(hue % 2 - 1));
  const [r, g, b] = [[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]][Math.floor(hue)];
  return [(r + .76 - c) * 255, (g + .76 - c) * 255, (b + .76 - c) * 255];
}

function validAmount(value: number | null | undefined): value is number {
  return value != null && Number.isFinite(value) && value >= 0;
}

export function creditSources(credits: WorkBuddyCredits): CreditSource[] {
  const balance = credits.remaining;
  if (!Number.isFinite(balance) || balance <= 0 || !credits.groups.every(group => validAmount(group.remaining))) return [];
  const accounted = credits.groups.reduce((sum, group) => sum + group.remaining, 0);
  const noise = Math.min(1e-9, balance * 1e-12, balance * Number.EPSILON * credits.groups.length);
  if (accounted - balance > Math.min(.005, balance * .0005) + noise) return [];

  const amounts = new Map<string, number>();
  for (const group of credits.groups) {
    const name = creditGroupName(group.name);
    if (name !== unclassified && group.remaining > 0) amounts.set(name, (amounts.get(name) ?? 0) + group.remaining);
  }
  if (!amounts.size) return [];
  const order = sources.map(([, name]) => name as string).filter(name => amounts.has(name));
  order.push(...[...amounts.keys()].filter(name => !order.includes(name)).sort());
  const remainder = balance - [...amounts.values()].reduce((sum, amount) => sum + amount, 0);
  if (remainder > noise) {
    amounts.set(unclassified, remainder);
    order.push(unclassified);
  }
  return order.map(name => {
    const amount = amounts.get(name)!;
    return { name, label: knownSource(name)?.[2] ?? name, amount, fraction: amount / balance, color: creditColor(name) };
  });
}

export function creditAmount(value: number | null | undefined): string {
  if (!validAmount(value)) return "—";
  if (value === 0) return "0";
  if (value > 0 && value < .01) return "<0.01";
  return value.toLocaleString("zh-CN", { maximumFractionDigits: 2 });
}
export function creditPercent(fraction: number): string {
  return fraction < .001 ? "<0.1%" : (Math.min(1, fraction) * 100).toFixed(1) + "%";
}

function creditDate(timestamp: number, zone: string): string {
  try { return dateKey(timestamp, zone === "local" ? Intl.DateTimeFormat().resolvedOptions().timeZone : zone); }
  catch { return ""; }
}

export function currentCredit(credits: WorkBuddyCredits, now: number): boolean {
  if (!credits.isCurrentDay || !validAmount(credits.sampledAtMs) || credits.sampledAtMs > now) return false;
  const date = creditDate(credits.sampledAtMs, credits.timeZone);
  return Boolean(date && date === creditDate(now, credits.timeZone));
}

export function todayCredit(credits: WorkBuddyCredits, now: number): CreditDay | undefined {
  if (!currentCredit(credits, now)) return undefined;
  return credits.days.find(day => day.date === creditDate(credits.sampledAtMs, credits.timeZone));
}

export function sandCounts(credits: WorkBuddyCredits, now: number): SandCounts {
  const balance = validAmount(credits.remaining) ? credits.remaining : 0;
  const day = todayCredit(credits, now);
  const spent = day?.coverage !== "unknown" && validAmount(day?.amount) ? day.amount : 0;
  const largest = Math.max(balance, spent);
  if (!largest) return { upperCount: 0, lowerCount: 0 };
  const upper = balance / largest, lower = spent / largest;
  let upperCount = Math.round(upper / (upper + lower) * grainCapacity);
  if (upper > 0) upperCount = Math.max(1, upperCount);
  if (lower > 0) upperCount = Math.min(grainCapacity - 1, upperCount);
  return { upperCount, lowerCount: grainCapacity - upperCount };
}

export function sameCreditScope(previous: WorkBuddyCredits, next: WorkBuddyCredits): boolean {
  return Boolean(next.accountScope && previous.accountScope === next.accountScope &&
    previous.timeZone === next.timeZone && previous.baselineAtMs === next.baselineAtMs);
}

function ledgerAmount(day: CreditDay | undefined): number | null {
  return day?.coverage === "complete" && validAmount(day.amount) ? day.amount : null;
}
function validCutoff(cutoff: number | null, day: CreditDay | undefined, now: number): cutoff is number {
  return cutoff != null && Boolean(day) && cutoff >= day!.startMs && cutoff <= now;
}

export type CreditMotion = "still" | "wait" | "flow";

export function creditMotion(previous: WorkBuddyCredits, incoming: WorkBuddyCredits, sessionOpenedAt: number, now: number): CreditMotion {
  if (!sameCreditScope(previous, incoming) || !validAmount(previous.remaining) || !validAmount(incoming.remaining)) return "still";
  const first = todayCredit(previous, now), next = todayCredit(incoming, now);
  const before = ledgerAmount(first), after = ledgerAmount(next);
  if (before === null || after === null || first?.date !== next?.date ||
      !validCutoff(previous.ledgerAsOfMs, first, now) || !validCutoff(incoming.ledgerAsOfMs, next, now)) return "still";
  const drop = previous.remaining - incoming.remaining;
  const charge = after - before;
  const newBalance = incoming.sampledAtMs > Math.max(sessionOpenedAt, previous.sampledAtMs);
  const newLedger = incoming.ledgerAsOfMs > Math.max(sessionOpenedAt, previous.ledgerAsOfMs);
  if (drop > 0 && newBalance && charge > 0 && newLedger && Math.abs(drop - charge) < .005) return "flow";
  if (drop > 0 && newBalance && charge === 0) return "wait";
  // The independently sampled ledger can also arrive before the corresponding balance.
  if (drop === 0 && charge > 0 && newLedger) return "wait";
  return "still";
}

export function creditDates(groups: CreditGroup[], now: number) {
  const scheduled = groups.filter(group => group.remaining > 0 && (group.expiresAtMs ?? 0) > now)
    .sort((a, b) => a.expiresAtMs! - b.expiresAtMs!);
  const expiry = scheduled.find(group => group.dateLabel?.includes("到期"));
  const refresh = scheduled.find(group => !group.dateLabel?.includes("到期") && /刷新|续订/.test(group.dateLabel ?? ""));
  return { expiry, refresh };
}

export function createCreditPairing() {
  let previous: WorkBuddyCredits | undefined;
  let waiting: WorkBuddyCredits | undefined;
  let confirmedAmount: number | null = null;
  return {
    reset(credit?: WorkBuddyCredits) {
      previous = credit;
      waiting = undefined;
      confirmedAmount = null;
    },
    observe(incoming: WorkBuddyCredits, openedAt: number | undefined, now: number) {
      const before = waiting ?? previous;
      previous = incoming;
      if (before && !sameCreditScope(before, incoming)) confirmedAmount = null;
      let decision = before && openedAt !== undefined ? creditMotion(before, incoming, openedAt, now) : "still";
      if (decision === "still" && before && openedAt !== undefined && sameCreditScope(before, incoming) &&
          ledgerAmount(todayCredit(before, now)) !== null && currentCredit(incoming, now) &&
          ledgerAmount(todayCredit(incoming, now)) === null &&
          incoming.remaining < before.remaining && incoming.sampledAtMs > Math.max(openedAt, before.sampledAtMs)) {
        // Pagination may deliver an intermediate partial ledger while a verified balance change is waiting.
        decision = "wait";
      }
      waiting = decision === "wait" ? before : undefined;
      if (decision === "flow" && before) {
        const amount = ledgerAmount(todayCredit(incoming, now))!;
        if (confirmedAmount == null || amount > confirmedAmount) {
          confirmedAmount = amount;
          return { motion: "flow" as const, before };
        }
      }
      return { motion: decision === "wait" ? "wait" as const : "still" as const };
    },
  };
}
