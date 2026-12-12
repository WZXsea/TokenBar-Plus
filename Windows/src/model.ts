import { generationSample } from "./performance";
import { snapshotSources } from "./merge";
import type { WorkBuddyCredits } from "./workbuddy";

export const platformNames = {
  codex: "Codex", claude: "Claude Code", grok: "Grok Build", antigravity: "Antigravity",
  zcode: "ZCode", workbuddy: "WorkBuddy",
} as const;
export type Platform = keyof typeof platformNames;
export const platformList = Object.keys(platformNames) as Platform[];
export const platformSettings = {
  claude: "showClaude", grok: "showGrok", antigravity: "showAntigravity", zcode: "showZcode", workbuddy: "showWorkbuddy",
} as const;
export function enabledPlatforms(settings?: Settings): Platform[] {
  return platformList.filter(platform => platform === "codex" || settings?.[platformSettings[platform]]);
}
export interface Tokens { input: number; output: number; cacheRead: number; cacheWrite: number; reasoning: number }
export interface GenerationMetrics { generatedTokens: number; durationMs: number }
export interface Totals {
  tokens: Tokens; costUsd: number; sessionCount: number; requestCount: number;
  averageGenerationTokensPerSecond?: number | null;
  generationMetrics?: GenerationMetrics | null;
  averageTimeToFirstTokenMs?: number | null; firstTokenSampleCount?: number;
  tokenCosts?: Tokens;
}
export interface Day extends Totals {
  date: string;
  models: Array<{ platform: string; model: string; provider?:string; tokens: Tokens; costUsd: number; sessionCount?:number;requestCount?:number }>;
}
export interface Request {
  id: string; platform: string; sessionId: string; physicalSessionId: string;
  isSubagent: boolean; agent?: string; model: string; startedAtMs: number; endedAtMs: number;
  reasoningEffort?: string | null;
  generationMetrics?: GenerationMetrics | null;
  modelDurationMs?: number; timeToFirstTokenMs?: number | null; tokens: Tokens; costUsd: number; costSource: string; serviceTier: string;
  sessionPath?: string; promptPreview?: string; outputPreview?: string; contributions?: Request[];
}
export interface Session {
  deviceId?: string; deviceName?: string;
  id: string; platform: string; title?: string; workspaceLabel?: string;
  startedAtMs: number; endedAtMs: number; tokens: Tokens; costUsd: number; models: string[]; requests: Request[];
}
export interface Source { platform: string; today: Totals; rangeTotals?: Totals; days: Day[]; weeklySinceReset?: { startedAtMs: number; totals: Totals } }
export interface MemoryPhase { total: number; input: number; cachedInput: number; cacheWriteInput: number; output: number; reasoningOutput: number }
export interface Snapshot {
  schemaVersion: number; generatedAtMs: number; timezone: string;
  today: Totals; days: Day[]; sessions: Session[]; sources?: Source[];
  rangeTotals?: Totals; weeklySinceReset?: Source["weeklySinceReset"];
  memoryUsage?: { observationCount: number; rangeTotals: { phase1: MemoryPhase; phase2: MemoryPhase }; lastMemoryReceivedAtMs?: number };
  pricingCatalog?: {source:string;updatedAtMs?:number;modelCount:number;status:string};
  pricingModels?: Array<{ platform: string; modelID: string }>;
}
export interface QuotaWindow { usedPercent: number; usageKnown?: boolean; windowMinutes?: number | null; resetsAtMs?: number | null }
export interface Quota {
  session?: QuotaWindow | null; weekly?: QuotaWindow | null; updatedAtMs: number; error?: string | null;
  availableResetCredits?: number | null; planType?: string | null;
  weeklyDaySegments?: Array<{ date: string; usedPercent: number }>;
  resetCredits?: { availableCount: number; nextExpiresAtMs?: number | null; credits: Array<{ status: string; expiresAtMs?: number | null }>; serverAvailableCount?: number | null } | null;
}
export const sectionNames = {
  speed: "生成速度", credits: "WorkBuddy 积分", quota: "账户额度", today: "今日用量",
  weekly: "本周重置以来", history: "使用记录", recent: "最近会话", memory: "Codex 记忆用量",
} as const;
export type DashboardSection = keyof typeof sectionNames;
export const defaultSections = Object.keys(sectionNames) as DashboardSection[];
export type TaskbarMetric = "todayTokens" | "weeklyRemaining" | "sessionRemaining" | "speed" | "todayCost" | "credits" | "hidden";
export type StatisticsTimeZone = "utc" | "local";
export type PriceTier = "any" | "standard" | "fast";
export type PriceRates = Record<"inputPerMillion" | "cachedInputPerMillion" | "cacheWritePerMillion" | "outputPerMillion", number>;
export interface PriceRule extends PriceRates {
  id: string; platform: Exclude<Platform, "workbuddy">; modelID: string; serviceTier?: PriceTier | null; enabled?: boolean | null;
}
export const taskbarMetrics: Array<[TaskbarMetric, string]> = [
  ["todayTokens", "今日 Token"], ["weeklyRemaining", "本周剩余额度"], ["sessionRemaining", "当前窗口剩余额度"],
  ["speed", "最近生成速率"], ["todayCost", "今日费用"], ["credits", "剩余积分"], ["hidden", "隐藏"],
];
export interface Settings {
  refreshSeconds: number; recentLimit: number; theme: string; showClaude: boolean; showGrok: boolean; showAntigravity: boolean;
  autostart: boolean; codexHome: string; claudeHome: string; grokHome: string; antigravityHome: string; codexBinary: string; memoryEnabled: boolean;
  syncEnabled: boolean; syncEndpoint: string; syncDeviceName: string;
  syncAllDevices: boolean;
  taskbarEnabled: boolean; taskbarPlatform: string; taskbarPosition: string;
  usesWeekdayWeeklyPacing: boolean;
  showZcode?: boolean; showWorkbuddy?: boolean; zcodeHome?: string; workbuddyHome?: string;
  statisticsTimeZone?: StatisticsTimeZone;
  taskbarTop?: TaskbarMetric; taskbarBottom?: TaskbarMetric; taskbarSparkline?: boolean; taskbarRotateModels?: boolean;
  customPricing?: PriceRule[];
  quotaPointer?: "swallow" | "nib"; quotaPointerPosition?: "orbit" | "center"; quotaLineStyle?: "thin" | "thick";
  accentColor?: string; sections?: DashboardSection[]; checkForUpdates?: boolean;
}
export interface SpeedPoint {
  endedAtMs: number; model: string; tokensPerSecond: number; isSubagent: boolean;
  timeToFirstTokenMs?: number | null; outputTokens: number; durationMs: number;
}
export interface SpeedSeries { latest: SpeedPoint | null; averageTokensPerSecond: number | null; points: SpeedPoint[] }
export type SpeedScope = "main" | "subagents" | "all";
export interface SpeedReport extends Record<SpeedScope, SpeedSeries> { todayTokensPerSecond: number | null }
export interface Dashboard {
  settings: Settings; snapshot?: Snapshot; quotas: Partial<Record<Platform, Quota>>;
  refreshing: boolean; error?: string; memoryStatus: string;
  remoteSnapshots: Remote[]; syncStatus: string;
  speeds?: Partial<Record<Platform, SpeedReport>>;
  update?: { tag: string; notes: string; assetName: string } | null; updateStatus?: string;
  credits?: WorkBuddyCredits | null;
  workbuddyConnected?: boolean; workbuddyLoading?: boolean; workbuddyStatus?: string;
}
export interface Remote { deviceId: string; deviceName: string; snapshot: Snapshot }
export const zeroTokens = (): Tokens => ({ input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0 });
export function tokenTotal(tokens: Tokens): number {
  return tokens.input + tokens.output + tokens.cacheRead + tokens.cacheWrite + tokens.reasoning;
}
export function compact(value: number): string {
  if (!Number.isFinite(value)) return "—";
  if (value >= 1e9) return (value / 1e9).toFixed(1).replace(/\.0$/, "") + "B";
  if (value >= 1e6) return (value / 1e6).toFixed(1).replace(/\.0$/, "") + "M";
  if (value >= 1e3) return (value / 1e3).toFixed(1).replace(/\.0$/, "") + "K";
  return Math.round(value).toLocaleString();
}
export function remainingPercent(window: QuotaWindow): number { return Math.max(0, Math.min(100, 100 - window.usedPercent)); }
export function weeklyPacing(window: QuotaWindow, measuredAt: number, weekdaysOnly = false, timezone: StatisticsTimeZone = "local") {
  const duration = (window.windowMinutes ?? 0) * 60000;
  const end = window.resetsAtMs;
  if (!Number.isFinite(window.usedPercent) || !Number.isFinite(duration) || duration <= 0 ||
      end == null || !Number.isFinite(end) || !Number.isFinite(measuredAt) ||
      measuredAt >= end || measuredAt < end - duration) return undefined;
  const start = end - duration;
  const elapsed = measuredAt - start;
  const actual = Math.max(0, Math.min(100, window.usedPercent));
  if (elapsed === 0 && actual > 0) return undefined;
  let expected = elapsed / duration * 100;
  const segments = weekdaysOnly ? 5 : 7;
  let day = Math.min(7, Math.floor(elapsed / (duration / 7)) + 1);
  if (weekdaysOnly) {
    let total = 0, consumed = 0, withinWorkday = false;
    const cursor = new Date(start);
    if (timezone === "utc") cursor.setUTCHours(0, 0, 0, 0);
    else cursor.setHours(0, 0, 0, 0);
    while (cursor.getTime() < end) {
      const dayStart = cursor.getTime(), weekday = timezone === "utc" ? cursor.getUTCDay() : cursor.getDay();
      // Calendar days preserve local midnight boundaries across DST changes.
      if (timezone === "utc") cursor.setUTCDate(cursor.getUTCDate() + 1);
      else cursor.setDate(cursor.getDate() + 1);
      if (weekday === 0 || weekday === 6) continue;
      const from = Math.max(start, dayStart), to = Math.min(end, cursor.getTime());
      if (from >= to) continue;
      total += to - from;
      consumed += Math.max(0, Math.min(to - from, measuredAt - from));
      withinWorkday ||= measuredAt >= from && measuredAt < to;
    }
    if (total <= 0) return undefined;
    expected = Math.max(0, Math.min(100, consumed / total * 100));
    day = Math.max(0, Math.min(5, withinWorkday ? Math.floor(expected / 20) + 1 : Math.ceil(expected / 20)));
  }
  return { day, segments, weekdaysOnly, actual, expected, delta: actual - expected };
}
export function quotaPaceComparison(delta: number) {
  return Math.abs(delta) < 1 ? { text: "接近基准", className: "" }
    : { text: (delta > 0 ? "高出 " : "低于 ") + Math.round(Math.abs(delta)) + " 个百分点",
      className: delta > 0 ? "over-pace" : "under-pace" };
}
export function cachePercentage(tokens: Tokens): string {
  const prompt = tokens.input + tokens.cacheWrite + tokens.cacheRead;
  return prompt > 0 ? (tokens.cacheRead / prompt * 100).toFixed(1) + "%" : "—";
}
export function displayedBuckets(tokens: Tokens) {
  return [
    {id:"input", label:"输入", value:tokens.input + tokens.cacheWrite},
    {id:"output", label:"输出", value:tokens.output},
    {id:"cache", label:"缓存", value:tokens.cacheRead},
    {id:"reasoning", label:"推理", value:tokens.reasoning},
  ];
}
export function cost(value: number): string {
  if (!Number.isFinite(value) || value < 0) return "—";
  return value > 0 && value < .01 ? "<$0.01" : "~$" + value.toFixed(2);
}
function menuCost(amount: number, reported: boolean): string {
  if (!Number.isFinite(amount) || amount < 0 || (amount === 0 && !reported)) return "—";
  if (amount > 0 && amount < 0.01) return "<$0.01";
  const value = amount >= 1e6 ? (amount / 1e6).toFixed(1) + "M"
    : amount >= 1e3 ? (amount / 1e3).toFixed(1) + "K" : amount.toFixed(2);
  return (reported ? "$" : "~$") + value;
}
export function sessionCost(session: Session): string {
  const reported = session.requests.length > 0 && session.requests.every(request => request.costSource === "providerReported");
  return menuCost(session.costUsd, reported);
}
export function requestCost(request: Request): string {
  return menuCost(request.costUsd, request.costSource === "providerReported");
}
export function dateKey(milliseconds: number, timezone = "UTC"): string {
  if (!Number.isFinite(milliseconds)) return "";
  const parts = new Intl.DateTimeFormat("zh-CN", { timeZone: timezone, year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(milliseconds);
  return ["year", "month", "day"].map(type => parts.find(part => part.type === type)?.value).join("-");
}
export function todayCost(totals: Totals, sessions: Session[], day: string, timezone = "UTC"): string {
  if (totals.costUsd > 0 || tokenTotal(totals.tokens) === 0) return cost(totals.costUsd);
  const priced = sessions.some(session => session.requests.some(turn =>
    (turn.contributions?.length ? turn.contributions : [turn]).some(request =>
      request.costSource !== "unknown" && dateKey(request.endedAtMs, timezone) === day)));
  return priced ? cost(totals.costUsd) : "—";
}
export function sourceFor(snapshot: Snapshot | undefined, platform: Platform): Source | undefined {
  return snapshot && snapshotSources(snapshot).find(source => source.platform === platform);
}
export function sessionsFor(snapshot: Snapshot | undefined, platform: Platform): Session[] {
  return (snapshot?.sessions ?? []).filter(s => s.platform === platform).sort((a, b) => b.endedAtMs - a.endedAtMs);
}
function physicalRequests(request: Request): Request[] {
  return request.contributions?.length ? request.contributions.flatMap(physicalRequests) : [request];
}
export function formatTPS(value: number | undefined): string | undefined {
  if (value == null || !Number.isFinite(value) || value <= 0) return undefined;
  if (value >= 1e6) return (value / 1e6).toFixed(1) + "M tok/s";
  if (value >= 1e3) return (value / 1e3).toFixed(1) + "K tok/s";
  return value.toFixed(1) + " tok/s";
}
export function formatFirstTokenTime(ms: number | null | undefined): string {
  if (ms == null || !Number.isFinite(ms) || ms < 0) return "—";
  return ms < 1000 ? Math.round(ms) + " ms" : (ms / 1000).toFixed(1) + " s";
}
export function firstTokenTime(request: Request): number | undefined {
  let total = 0, count = 0;
  for (const row of physicalRequests(request)) {
    const ms = row.timeToFirstTokenMs;
    if (ms != null && Number.isFinite(ms) && ms >= 0) { total += ms; count++; }
  }
  return count ? total / count : undefined;
}
function describeModels(requests: Request[], fallbackModels: string[] = [], includeTPS = false): string[] {
  const models = new Map<string, { efforts: Set<string>; tokens: number; durationMs: number; firstTokenMs: number; firstTokenCount: number }>();
  for (const request of requests) {
    const model = request.model?.trim() || "unknown";
    const entry = models.get(model) ?? { efforts: new Set<string>(), tokens: 0, durationMs: 0, firstTokenMs: 0, firstTokenCount: 0 };
    entry.efforts.add(request.reasoningEffort?.trim() || "未记录");
    const sample = generationSample(request);
    if (sample) {
      entry.tokens += sample.generatedTokens;
      entry.durationMs += sample.durationMs;
    }
    const first = request.timeToFirstTokenMs;
    if (first != null && Number.isFinite(first) && first >= 0) {
      entry.firstTokenMs += first;
      entry.firstTokenCount++;
    }
    models.set(model, entry);
  }
  for (const model of fallbackModels) if (!models.has(model)) models.set(model, { efforts: new Set(["未记录"]), tokens: 0, durationMs: 0, firstTokenMs: 0, firstTokenCount: 0 });
  if (!models.size) models.set("unknown", { efforts: new Set(["未记录"]), tokens: 0, durationMs: 0, firstTokenMs: 0, firstTokenCount: 0 });
  const levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "auto", "未记录"];
  return [...models].map(([model, entry]) => {
    let line = (model === "unknown" ? "模型未记录" : model) + " · 推理强度 "
      + [...entry.efforts].sort((a, b) => levels.indexOf(a) - levels.indexOf(b) || a.localeCompare(b)).join(" / ");
    if (includeTPS && entry.durationMs > 0 && entry.tokens > 0) {
      const rate = entry.tokens * 1000 / entry.durationMs;
      const tps = formatTPS(rate);
      if (tps) line += " · " + tps;
    }
    if (entry.firstTokenCount) line += " · 平均首字 " + formatFirstTokenTime(entry.firstTokenMs / entry.firstTokenCount);
    return line;
  });
}
export function sessionModelDetails(session: Session, includeTPS = true): string[] {
  return describeModels(session.requests.flatMap(physicalRequests), session.models, includeTPS);
}
export function requestModelDetails(request: Request): string[] {
  return describeModels(physicalRequests(request), [], false);
}
export function locator(session: Session, request?: Request): string {
  return "platform=" + session.platform + " session_id=" + (request?.physicalSessionId ?? session.id)
    + (request ? " request_range=" + request.startedAtMs + ".." + request.endedAtMs : "");
}
export function throughput(request: Request): number | undefined {
  const leaves = request.contributions?.length ? request.contributions : [request];
  let tokens = 0, milliseconds = 0;
  for (const row of leaves) {
    const sample = generationSample(row);
    if (sample) {
      tokens += sample.generatedTokens;
      milliseconds += sample.durationMs;
    }
  }
  return milliseconds > 0 ? tokens * 1000 / milliseconds : undefined;
}
export function sessionThroughput(session: Session): number | undefined {
  const leaves = session.requests.flatMap(physicalRequests);
  let tokens = 0, milliseconds = 0;
  for (const row of leaves) {
    const sample = generationSample(row);
    if (sample) {
      tokens += sample.generatedTokens;
      milliseconds += sample.durationMs;
    }
  }
  return milliseconds > 0 && tokens > 0 ? tokens * 1000 / milliseconds : undefined;
}
export function sessionKey(session: Session): string { return (session.deviceId ?? "local") + ":" + session.platform + ":" + session.id; }
export { mergedSnapshot, currentRemotes } from "./merge";
