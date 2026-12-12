import { dateKey, enabledPlatforms, type Dashboard, type Snapshot } from "./model";

export const yearHistoryLifetimeMs = 300_000;
const yearHistoryChangeDelayMs = 15_000;
const activityKeys = new WeakMap<Snapshot, string>();

export interface YearHistoryKey { scope: string; activity: string }
export interface YearHistoryResult extends YearHistoryKey {
  checkedAt: number;
  snapshot?: Snapshot;
  error?: string;
}

export function yearHistoryKey(dashboard: Dashboard | undefined, timezone: string, now: number): YearHistoryKey {
  const settings = dashboard?.settings;
  const snapshot = dashboard?.snapshot;
  const scope = JSON.stringify([
    timezone, dateKey(now, timezone), enabledPlatforms(settings), settings?.customPricing ?? [],
    settings?.codexHome, settings?.claudeHome, settings?.grokHome, settings?.antigravityHome, settings?.zcodeHome, settings?.workbuddyHome,
  ]);
  if (!snapshot) return { scope, activity: "" };
  let activity = activityKeys.get(snapshot);
  if (activity === undefined) {
    // Polling advances generatedAtMs even when the inputs to the historical chart are identical.
    const lastRequest = snapshot.sessions.reduce((latest, session) => Math.max(latest, session.endedAtMs), 0);
    activity = JSON.stringify([
      snapshot.timezone, snapshot.pricingCatalog?.updatedAtMs ?? null, lastRequest, snapshot.today.requestCount,
      snapshot.days, snapshot.sources?.map(source => [source.platform, source.days]),
    ]);
    activityKeys.set(snapshot, activity);
  }
  return { scope, activity };
}

export function yearHistoryDelay(request: YearHistoryKey, cached: YearHistoryResult | undefined, now: number): number {
  if (!cached || cached.scope !== request.scope) return 0;
  const interval = cached.activity === request.activity ? yearHistoryLifetimeMs : yearHistoryChangeDelayMs;
  return Math.max(0, cached.checkedAt + interval - now);
}
