import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { compact, cost, locator, sessionsFor, sourceFor, throughput, tokenTotal, mergedSnapshot, sessionKey, sessionCost, requestCost, todayCost,
  cachePercentage, displayedBuckets, sessionModelDetails, requestModelDetails, currentRemotes, formatTPS, firstTokenTime, formatFirstTokenTime,
  platformNames as names, platformList, platformSettings, enabledPlatforms, taskbarMetrics, defaultSections,
  type Dashboard, type Day, type Platform, type Request, type Session, type Settings, type Snapshot, type Tokens, type Totals } from "./model";
import { el } from "./dom";
import { createSpeedPanel } from "./speed-view";
import { historyBars, historyModels, uncategorizedModel, type HistoryBar, type HistoryRange } from "./history";
import { modelColor } from "./speed";
import { planBadge, quotaBody } from "./quota-view";
import { sectionEditor } from "./layout-settings";
import { pricingEditor } from "./pricing-settings";
import { createWorkBuddyPanel } from "./workbuddy-view";
import { yearHistoryDelay, yearHistoryKey, type YearHistoryKey, type YearHistoryResult } from "./year-history";
import { defaultAppearance, paintSkin, readAppearance, resolvedSkin, type Appearance, type LegacyTheme } from "./appearance";
import { appearanceSettings } from "./appearance-settings";
import { organizeSettings } from "./settings-navigation";
import "./style.css";
import "./skins.css";

const app = document.querySelector<HTMLDivElement>("#app")!;
let data: Dashboard | undefined;
let platform: Platform = "codex";
type View = "dashboard" | "settings" | "sessions" | "session";
let view: View = "dashboard";
let renderedView: View | undefined;
let renderedPlatform: Platform | undefined;
let selectedSession: string | undefined;
let sessionReturnView: "dashboard" | "sessions" = "dashboard";
let chartRange: HistoryRange = 7;
let yearHistory: YearHistoryResult | undefined;
let yearRequest: YearHistoryKey | undefined;
let yearReloadTimer: ReturnType<typeof setTimeout> | undefined;
const hiddenHistoryModels = new Map<Platform, Set<string>>();
const inspectedDates = new Map<string, string>();
const pinnedDates = new Map<string, string>();
const scrollPositions = new Map<string, number>();
const sectionOpen = new Map<string, boolean>();
const mergedSnapshots = new WeakMap<Dashboard, Snapshot>();
let pinned = false;
let allDevices = true;
let dashboardGeneration = 0;
const speed = createSpeedPanel();
let creditsPanel: ReturnType<typeof createWorkBuddyPanel> | undefined;
let panelOpen = false;
let panelLifecycleEvent = false;
let panelMotion: Animation | undefined;
let panelClosing = false;
type PanelEntryOrigin = [number, number];
let skinMotion: Animation | undefined;
const darkMode = matchMedia("(prefers-color-scheme: dark)");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
let appearance: Readonly<Appearance> = defaultAppearance;
let appearanceSave = Promise.resolve();
let paintedAppearance = "";
let appearancePage: ReturnType<typeof appearanceSettings> | undefined;
let settingsNavigation: ReturnType<typeof organizeSettings> | undefined;
let settingsDraft: HTMLElement | undefined;
let settingsWindow = Promise.resolve();
let taskbarStatusRequest = 0;

function fitSettingsWindow(open: boolean) {
  settingsWindow = settingsWindow.then(async () => {
    if ((view === "settings") === open) await invoke("set_settings_window", { open });
  }).catch(notify);
}

function classicAppearance(): { theme: LegacyTheme; accent?: string } {
  const theme = data?.settings.theme;
  return { theme: theme === "dark" || theme === "light" ? theme : "system", accent: data?.settings.accentColor };
}
function updateAppearance(animate = false) {
  const skin = resolvedSkin(appearance, darkMode.matches);
  const classic = classicAppearance();
  const next = JSON.stringify([skin.id, appearance.textureEnabled, appearance.compact, classic]);
  if (next === paintedAppearance) return false;
  const priorSkin = document.documentElement.dataset.skin;
  paintedAppearance = next;
  paintSkin(document.documentElement, skin, appearance.textureEnabled, classic.theme, classic.accent);
  document.documentElement.dataset.compact = String(appearance.compact);
  appearancePage?.update();
  if (animate && panelOpen && priorSkin !== skin.id && !reducedMotion.matches && !document.hidden) {
    skinMotion?.cancel();
    skinMotion = app.animate([{ opacity: .88 }, { opacity: 1 }], { duration: 175, easing: "ease-out" });
  }
  return true;
}
function changeAppearance(next: Appearance) {
  appearance = next;
  if (!updateAppearance(true)) appearancePage?.update();
  appearanceSave = appearanceSave.then(() => invoke<void>("save_appearance", { preferences: next })).catch(notify);
}

darkMode.addEventListener("change", () => updateAppearance(true));
reducedMotion.addEventListener("change", () => { panelMotion?.cancel(); skinMotion?.cancel(); });
window.addEventListener("resize", () => settingsNavigation?.update());

function statisticsTimeZone(): string {
  return data?.settings.statisticsTimeZone === "local" ? Intl.DateTimeFormat().resolvedOptions().timeZone : "UTC";
}
function button(label: string, action: () => unknown, className = ""): HTMLButtonElement {
  const node = el("button", className, label);
  node.type = "button";
  node.addEventListener("click", () => Promise.resolve().then(action).catch(notify));
  return node;
}
function modelDetails(lines: string[], className = "model-details muted small"): HTMLElement {
  const node = el("div", className);
  for (const line of lines) node.append(el("div", "", line));
  return node;
}
function notify(error: unknown) {
  app.querySelector(".toast")?.remove();
  const toast = el("div", "toast", String(error));
  toast.setAttribute("role", "status");
  app.append(toast);
  setTimeout(() => toast.remove(), 4500);
}
async function copy(text: string) {
  await invoke("copy_text", { text });
  notify("已复制");
}
function dateTime(ms?: number): string {
  return ms ? new Date(ms).toLocaleString("zh-CN", { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" }) : "时间未知";
}
function age(ms?: number): string {
  if (!ms) return "等待数据";
  const minutes = Math.max(0, Math.floor((Date.now() - ms) / 60000));
  return minutes < 1 ? "刚刚更新" : minutes < 60 ? minutes + " 分钟前更新" : dateTime(ms) + " 更新";
}
function tokenRows(tokens: Tokens): HTMLElement {
  const row = el("div", "token-rows");
  for (const [key, label] of [["input", "输入"], ["output", "输出"], ["cacheRead", "缓存读取"], ["cacheWrite", "缓存写入"], ["reasoning", "推理"]] as const) {
    const item = el("div");
    item.append(el("span", "muted", label), el("strong", "", compact(tokens[key])));
    row.append(item);
  }
  return row;
}
function sectionTitle(title: string, aside?: HTMLElement): HTMLElement {
  const node = el("div", "section-title");
  node.append(el("h2", "", title));
  if (aside) node.append(aside);
  return node;
}
function header(): HTMLElement {
  const node = el("header", "titlebar");
  const brand = el("div", "brand");
  brand.append(el("strong", "", "TokenBar"));
  brand.addEventListener("mousedown", event => { if (event.button === 0) void getCurrentWindow().startDragging(); });
  const actions = el("div", "actions");
  const pin = button(pinned ? "●" : "○", async () => {
    await invoke("set_pinned", { pinned: !pinned });
    pinned = !pinned;
    pin.textContent = pinned ? "●" : "○";
    pin.classList.toggle("active", pinned);
    pin.title = pinned ? "取消固定窗口" : "固定窗口";
    pin.setAttribute("aria-label", pin.title);
    pin.setAttribute("aria-pressed", String(pinned));
  }, pinned ? "icon active" : "icon");
  pin.title = pinned ? "取消固定窗口" : "固定窗口";
  pin.setAttribute("aria-label", pin.title);
  pin.setAttribute("aria-pressed", String(pinned));
  const settings = button("⚙", () => { view = "settings"; render(); }, "icon");
  settings.title = "设置"; settings.setAttribute("aria-label", "设置");
  const close = button("×", hidePanel, "icon");
  close.title = "收起到托盘"; close.setAttribute("aria-label", close.title);
  actions.append(pin, settings, close);
  node.append(brand, actions);
  return node;
}

function totalLabel(tokens: Tokens): HTMLElement {
  const label = el("div", "total-label");
  label.append(el("strong", "", compact(tokenTotal(tokens))), el("span", "muted", "Token"));
  return label;
}
function stackedBar(tokens: Tokens): HTMLElement {
  const bar = el("div", "token-stack");
  const total = tokenTotal(tokens);
  for (const bucket of displayedBuckets(tokens)) {
    if (!bucket.value) continue;
    const part = el("span", "bucket-" + bucket.id);
    part.style.width = bucket.value / Math.max(1, total) * 100 + "%";
    part.title = bucket.label + " " + compact(bucket.value); bar.append(part);
  }
  return bar;
}
function totalsSection(title: string, totals: Totals, costText: string, detailed: boolean): HTMLElement {
  const section = el("section", "card totals-section");
  section.append(sectionTitle(title, totalLabel(totals.tokens)), stackedBar(totals.tokens));
  if (detailed) {
    const legend = el("div", "token-legend");
    const prices = totals.tokenCosts ? displayedBuckets(totals.tokenCosts) : [];
    for (const bucket of displayedBuckets(totals.tokens)) {
      const row = el("div", "legend-item");
      const caption = el("span", "muted");
      caption.append(el("i", "bucket-" + bucket.id), document.createTextNode(bucket.label));
      row.append(caption, el("strong", "", compact(bucket.value)));
      const price = prices.find(p => p.id === bucket.id);
      if (price) row.append(el("span", "cost tiny", cost(price.value)));
      legend.append(row);
    }
    section.append(legend);
  }
  const meta = el("div", "totals-meta");
  meta.append(el("span", "muted", "缓存 " + cachePercentage(totals.tokens) + " · " + totals.sessionCount + " 个会话 · " + totals.requestCount + " 轮"),
    el("strong", "cost", costText));
  section.append(meta);
  if (detailed) {
    const tps = formatTPS(totals.averageGenerationTokensPerSecond ?? undefined);
    const metrics = el("p", "muted small", (tps ? "平均 " + tps + " · " : "")
      + "平均首 Token " + formatFirstTokenTime(totals.averageTimeToFirstTokenMs));
    metrics.title = "首 Token 时间按有记录的请求计算。";
    section.append(metrics);
  }
  return section;
}
function panelSection(key: string, section: HTMLElement, openByDefault = true): HTMLDetailsElement {
  const result = el("details", "card dash-section");
  result.dataset.panel = key;
  result.dataset.focusScope = key;
  result.open = sectionOpen.get(key) ?? openByDefault;
  const summary = el("summary", "dash-summary");
  summary.dataset.focusId = "summary";
  const heading = section.querySelector(".section-title")!;
  summary.append(...heading.children);
  heading.remove();
  const body = el("div", section.className.replace(/^card ?/, "dash-body "));
  body.append(...section.children);
  result.append(summary, body);
  result.addEventListener("toggle", () => { if (result.isConnected) sectionOpen.set(key, result.open); });
  return result;
}

function dashboard(): HTMLElement[] {
  const panels: HTMLElement[] = [];
  const sections = data?.settings.sections ?? defaultSections;
  function arranged() {
    const entries = new Map(panels.map(node => [node.dataset.panel, node]));
    return Array.from(new Set(["platforms", "devices", "update", "error", ...sections, "usage", "pricing", "cost-note"]))
      .flatMap(key => {
        const entry = entries.get(key);
        return entry ? [entry] : [];
      });
  }
  const tabs = el("nav", "provider-tabs"); tabs.setAttribute("aria-label", "平台");
  tabs.dataset.panel = "platforms";
  const platforms = enabledPlatforms(data?.settings);
  tabs.style.setProperty("--platform-count", String(platforms.length));
  for (const item of platforms) {
    const tab = button(names[item], () => {
      if (item === platform) return;
      platform = item;
      render();
      return invoke("set_active_platform", { platform: item });
    }, item === platform ? "selected" : "");
    tab.dataset.focusId = item;
    tab.setAttribute("aria-pressed", String(platform === item)); tabs.append(tab);
  }
  panels.push(tabs);
  if (data?.settings.syncEnabled) {
    const devices = el("div", "device-scope");
    devices.dataset.panel = "devices";
    const selector = el("select");
    selector.setAttribute("aria-label", "统计设备");
    selector.dataset.focusId = "scope";
    const count = data.snapshot ? currentRemotes(data.snapshot, data.remoteSnapshots).length : data.remoteSnapshots.length;
    for (const [value, label] of [["local", "本机"], ["all", "全部设备（" + (1 + count) + "）"]]) {
      const option = el("option", "", label); option.value = value; selector.append(option);
    }
    selector.value = allDevices ? "all" : "local";
    selector.selectedOptions[0]?.setAttribute("selected", "");
    selector.addEventListener("change", () => {
      allDevices = selector.value === "all";
      render();
      void invoke("set_sync_scope", { allDevices }).catch(notify);
    });
    devices.append(selector, el("span", "muted small", data.syncStatus));
    panels.push(devices);
  }
  if (sections.includes("speed")) {
    speed.section.dataset.panel = "speed";
    speed.update(platform, data?.speeds?.[platform], statisticsTimeZone());
    panels.push(speed.section);
  }
  if (platform === "workbuddy" && sections.includes("credits")) {
    creditsPanel ??= createWorkBuddyPanel(notify);
    creditsPanel.update(data);
    panels.push(creditsPanel.section);
  }
  if (data?.update) {
    const update = releaseSummary(data.update, false);
    update.dataset.panel = "update";
    panels.push(update);
  }
  const quota = data?.quotas[platform];
  if (sections.includes("quota") && (quota || (["codex", "claude", "grok", "antigravity"] as Platform[]).includes(platform))) {
    const quotaCard = el("section", "card");
    const info = el("span", "quota-info muted small");
    const badge = planBadge(quota?.planType);
    if (badge) info.append(badge);
    info.append(document.createTextNode(quota?.updatedAtMs ? dateTime(quota.updatedAtMs) + " 采样" : "本机"));
    quotaCard.append(sectionTitle("账户额度", info));
    if (quota && data) quotaCard.append(quotaBody(quota, data.settings));
    if (quota?.error) quotaCard.append(el("p", "notice", (quota.session || quota.weekly ? "上次结果 · " : "") + quota.error));
    else if (!quota?.session && !quota?.weekly) quotaCard.append(el("p", "muted", data?.refreshing ? "正在读取额度…" : "等待额度记录"));
    panels.push(panelSection("quota", quotaCard));
  }
  if (data?.error) {
    const error = el("p", "notice error", data.error + (data.snapshot ? " 当前显示上次统计。" : ""));
    error.dataset.panel = "error";
    panels.push(error);
  }
  const snapshot = visibleSnapshot();
  const source = sourceFor(snapshot, platform);
  if (!data?.snapshot) {
    const loading = el("section", "empty");
    loading.dataset.panel = "usage";
    loading.append(el("div", data?.refreshing ? "spinner" : ""), el("h2", "", data?.refreshing ? "正在读取本地活动" : "等待活动记录"));
    panels.push(loading);
    return arranged();
  }
  const sessions = sessionsFor(snapshot, platform);
  if (source) {
    if (sections.includes("today")) panels.push(panelSection("today", totalsSection("今日用量", source.today,
      todayCost(source.today, sessions, source.days.at(-1)?.date ?? "", statisticsTimeZone()), true)));
    if (sections.includes("weekly") && source.weeklySinceReset) {
      const totals = source.weeklySinceReset.totals;
      panels.push(panelSection("weekly", totalsSection("本周重置以来", totals, totals.costUsd === 0 && tokenTotal(totals.tokens) > 0 ? "—" : cost(totals.costUsd), false)));
    }
  } else {
    const empty = el("p", "dash-empty muted", "近 30 天暂无 " + names[platform] + " 的活动记录。");
    empty.dataset.panel = "usage";
    panels.push(empty);
  }

  if (sections.includes("history")) panels.push(activityChart(source?.days ?? []));
  if (sections.includes("recent")) panels.push(recentSection(sessions, data.settings.recentLimit ?? 3));
  if (sections.includes("memory") && platform === "codex") {
    const memory = data.snapshot.memoryUsage;
    if (memory || data.settings.memoryEnabled) {
      const card = el("section", "card");
      card.append(sectionTitle("Codex 记忆用量", el("span", "muted small", "本机 · 近 30 天")));
      if (memory) {
        const line = el("div", "weekly");
        line.append(el("span", "", "阶段 1 · " + compact(memory.rangeTotals.phase1.total)),
          el("span", "", "阶段 2 · " + compact(memory.rangeTotals.phase2.total)));
        card.append(line, el("p", "muted small", memory.observationCount + " 条观测 · " + (memory.lastMemoryReceivedAtMs ? dateTime(memory.lastMemoryReceivedAtMs) : "等待记忆指标")));
      }
      card.append(el("p", "muted small", data.memoryStatus)); panels.push(panelSection("memory", card, false));
    }
  }
  const pricing = data.snapshot.pricingCatalog;
  if (platform !== "grok" && pricing) {
    const source = pricing.source === "openrouter" ? "本机价格表：OpenRouter" : "本机价格表：内置";
    const status = pricing.status === "update-failed" || pricing.status === "retry-wait" ? " · 更新暂不可用" : "";
    const updated = pricing.updatedAtMs ? " · " + dateTime(pricing.updatedAtMs) + " 更新" : "";
    const note = el("p", "footnote", source + updated + status);
    note.dataset.panel = "pricing";
    panels.push(note);
  }
  if (sections.includes("today") || sections.includes("history") || sections.includes("recent")) {
    const note = el("p", "footnote", platform === "grok" ? "费用来自 Grok 本地记录 · 请求内容仅在本机读取" : "费用按当前报价估算 · 请求内容仅在本机读取");
    note.dataset.panel = "cost-note";
    panels.push(note);
  }
  return arranged();
}

function recentSection(sessions: Session[], recentLimit: number) {
  const recent = el("section", "card sessions");
  recent.append(sectionTitle("最近会话", el("span", "muted small", sessions.length + " 个")));
  for (const session of sessions.slice(0, recentLimit)) recent.append(sessionRow(session, "dashboard"));
  if (!sessions.length) recent.append(el("p", "muted", "暂无会话记录。"));
  if (sessions.length > recentLimit) {
    const more = button("更多会话 ›", () => { view = "sessions"; render(); }, "more-sessions");
    more.dataset.focusId = "more";
    recent.append(more);
  }
  return panelSection("recent", recent);
}

function releaseSummary(release: NonNullable<Dashboard["update"]>, showNotes: boolean) {
  const notice = el("div", "release-summary");
  const label = el("strong", "", release.tag + " 可更新");
  const link = button("查看发行说明", () => invoke("open_release", { tag: release.tag }), "small");
  link.dataset.focusId = "release";
  const download = button("下载 Windows x64 安装包", () => invoke("open_update_asset", { tag: release.tag }), "small");
  download.dataset.focusId = "download";
  const actions = el("div", "release-actions");
  actions.append(download, link);
  notice.append(label, el("p", "release-asset muted small", release.assetName), actions);
  if (showNotes && release.notes.trim()) notice.append(el("p", "release-notes muted small", release.notes));
  return notice;
}

async function refreshTaskbarStatus() {
  const field = app.querySelector<HTMLElement>("[data-taskbar-status]");
  if (!field) return;
  const request = ++taskbarStatusRequest;
  const status = await invoke<{ message: string }>("get_taskbar_status")
    .catch(() => ({ message: "任务栏状态暂时不可用" }));
  if (request === taskbarStatusRequest && field.isConnected) field.textContent = status.message;
}

function updateSettingsStatus() {
  for (const key of ["syncStatus", "memoryStatus"] as const) {
    const field = app.querySelector<HTMLElement>(`[data-setting-status="${key}"]`);
    if (field && data && field.textContent !== data[key]) field.textContent = data[key];
  }
  const status = app.querySelector<HTMLElement>("[data-update-status]");
  if (!status) return;
  const message = data?.updateStatus ?? "";
  if (status.textContent !== message) status.textContent = message;
  const release = app.querySelector("[data-update-release]");
  const latest = data?.update;
  const releaseKey = latest ? JSON.stringify([latest.tag, latest.assetName, latest.notes]) : undefined;
  if (release && release.firstElementChild?.getAttribute("data-release-tag") !== releaseKey) {
    release.replaceChildren();
    if (latest && releaseKey) {
      const summary = releaseSummary(latest, true);
      summary.dataset.releaseTag = releaseKey;
      release.append(summary);
    }
  }
}

function sessionRow(session: Session, returnView: "dashboard" | "sessions"): HTMLElement {
  const row = button("", () => {
    selectedSession = sessionKey(session);
    sessionReturnView = returnView;
    view = "session";
    render();
  }, "session-row");
  row.dataset.focusId = sessionKey(session);
  const title = el("div", "session-title", session.title || session.requests[0]?.promptPreview || session.id);
  const sub = el("div", "session-meta muted");
  const usage = el("span", "session-usage");
  const price = el("span", "cost", sessionCost(session));
  price.title = price.textContent === "—" ? "费用未知" : "会话费用：" + price.textContent;
  usage.append(el("span", "", compact(tokenTotal(session.tokens))), price, el("span", "", "›"));
  const context = [session.deviceId ? session.deviceName || "远端设备" : "本机", session.workspaceLabel, dateTime(session.endedAtMs)].filter(Boolean);
  sub.append(el("span", "", context.join(" · ")), usage);
  row.append(title, modelDetails(sessionModelDetails(session), "session-models muted"), sub);
  return row;
}

function sessionsView(): HTMLElement {
  const main = el("main", "content session-list");
  const sessions = sessionsFor(visibleSnapshot(), platform);
  main.append(button("‹ 返回面板", () => { view = "dashboard"; render(); }, "back"),
    el("h1", "", "全部会话"), el("p", "muted small", names[platform] + " · " + sessions.length + " 个会话"));
  for (const session of sessions) main.append(sessionRow(session, "sessions"));
  return main;
}

function stopYearReload() {
  clearTimeout(yearReloadTimer);
  yearReloadTimer = undefined;
}

function loadYearHistory() {
  stopYearReload();
  const now = Date.now();
  const key = yearHistoryKey(data, statisticsTimeZone(), now);
  const cached = yearHistory?.scope === key.scope ? yearHistory : undefined;
  if (!panelOpen || document.hidden || yearRequest) return cached;
  const delay = yearHistoryDelay(key, cached, now);
  if (delay) {
    yearReloadTimer = setTimeout(render, delay);
    return cached;
  }
  yearRequest = key;
  void invoke<Snapshot>("get_year_history").then(snapshot => {
    yearHistory = { ...key, checkedAt: Date.now(), snapshot };
  }).catch(error => {
    yearHistory = { ...key, checkedAt: Date.now(), snapshot: cached?.snapshot, error: String(error) };
  }).finally(() => {
    yearRequest = undefined;
    if (panelOpen && !document.hidden && view === "dashboard" && chartRange === 12) render();
  });
  return cached;
}

function activityChart(days: Day[]): HTMLElement {
  const card = el("section", "card");
  const chartPlatform = platform;
  const range = chartRange;
  const toggle = el("div", "segmented history-range");
  toggle.setAttribute("role", "group");
  toggle.setAttribute("aria-label", "历史时间范围");
  for (const value of [7, 30, 12] as const) {
    const selected = value === range;
    const control = button(value === 12 ? "近 12 个月" : "近 " + value + " 天", () => {
      if (chartRange === value) return;
      chartRange = value;
      render();
    }, selected ? "selected" : "");
    control.dataset.focusId = String(value);
    control.setAttribute("aria-pressed", String(selected));
    toggle.append(control);
  }
  const status = range === 12 ? loadYearHistory() : undefined;
  if (range === 12) {
    if (!status?.snapshot) {
      card.append(sectionTitle("使用记录", el("span", "muted small", "本机")), toggle);
      const message = el("p", status?.error ? "notice" : "muted small",
        status?.error ? "无法读取本机年度记录：" + status.error : "正在读取本机年度记录…");
      card.append(message);
      if (status?.error) card.append(button("重试", () => { yearHistory = undefined; render(); }, "small"));
      return panelSection("history", card);
    }
    days = sourceFor(status.snapshot, chartPlatform)?.days ?? [];
  }
  const lastDay = status?.snapshot?.days.at(-1)?.date;
  const visible = historyBars(days, range, lastDay);
  const models = historyModels(visible).filter(([, count]) => count > 0);
  const hidden = hiddenHistoryModels.get(chartPlatform) ?? new Set<string>();
  const selectedModels = models.filter(([model]) => !hidden.has(model));
  const modelCounts = (bar: HistoryBar) => selectedModels.map(([model]) => [model, bar.models.get(model) ?? 0] as const);
  const barTotal = (bar: HistoryBar) => modelCounts(bar).reduce((sum, [, count]) => sum + count, 0);
  const total = selectedModels.reduce((sum, [, count]) => sum + count, 0);
  const tint = (model: string) => model === uncategorizedModel ? "var(--muted)" : modelColor(model);
  const readout = el("strong", "range-total", compact(total) + " Token");
  if (range === 12) readout.title = "近 12 个月 · 本机";
  card.append(sectionTitle("使用记录", readout), toggle);
  if (status?.error && !yearRequest) {
    card.append(el("p", "notice", "年度记录刷新失败，当前显示上次数据。"),
      button("重试", () => { yearHistory = undefined; render(); }, "small"));
  }

  const legend = el("div", "history-legend speed-filters");
  legend.setAttribute("role", "group");
  legend.setAttribute("aria-label", "切换图中显示的模型");
  for (const [name, count] of models) {
    const enabled = !hidden.has(name);
    const item = button(name, () => {
      if (hidden.has(name)) hidden.delete(name);
      else hidden.add(name);
      hiddenHistoryModels.set(chartPlatform, hidden);
      render();
    });
    item.dataset.focusId = "model:" + name;
    item.setAttribute("aria-pressed", String(enabled));
    item.title = name + " · " + compact(count) + " Token";
    const dot = el("i");
    dot.style.backgroundColor = tint(name);
    item.prepend(dot);
    legend.append(item);
  }
  if (models.length) card.append(legend);

  const max = Math.max(1, ...visible.map(barTotal));
  const chart = el("div", "history-plot");
  const axis = el("div", "history-axis muted");
  axis.append(el("span", "", models.length ? compact(max) : "0"), el("span", "", "0"));
  const columns = el("div", "chart");
  chart.append(axis, columns);
  const detail = el("div", "chart-detail muted small");
  const hint = !models.length ? "暂无用量记录" : !selectedModels.length ? "启用模型后显示用量" : "选择日期查看各模型用量";
  const inspectKey = range + ":" + chartPlatform;
  for (const [index, bar] of visible.entries()) {
    const count = barTotal(bar);
    const control = button("", () => {
      if (pinnedDates.get(inspectKey) === bar.label) pinnedDates.delete(inspectKey);
      else pinnedDates.set(inspectKey, bar.label);
      for (const column of columns.querySelectorAll<HTMLElement>(".chart-column")) {
        column.setAttribute("aria-pressed", String(pinnedDates.get(inspectKey) === column.dataset.focusId));
      }
      inspect(bar);
    }, "chart-column");
    control.dataset.focusId = bar.label;
    control.setAttribute("aria-label", bar.label + "，" + compact(count) + " Token");
    control.setAttribute("aria-pressed", String(pinnedDates.get(inspectKey) === bar.label));
    const stack = el("span", "bar");
    stack.style.height = Math.max(count ? 3 : 1, count / max * 65) + "px";
    for (const [model, amount] of modelCounts(bar)) {
      if (!amount) continue;
      const segment = el("span");
      segment.style.backgroundColor = tint(model);
      segment.style.flexGrow = String(amount / count);
      stack.append(segment);
    }
    const label = bar.label.slice(5);
    const showLabel = visible.length <= 7 || index === 0 || index === visible.length - 1 || range === 12 && index % 3 === 0;
    control.append(stack, el("span", "chart-date muted", showLabel ? label : ""));
    control.addEventListener("mouseenter", () => inspect(bar));
    control.addEventListener("focus", () => inspect(bar));
    columns.append(control);
  }
  function inspect(bar?: HistoryBar) {
    if (!bar) {
      inspectedDates.delete(inspectKey);
      detail.textContent = hint;
      return;
    }
    inspectedDates.set(inspectKey, bar.label);
    const amount = barTotal(bar);
    detail.replaceChildren(el("strong", "", bar.label + " · " + compact(amount) + " Token"));
    for (const [model, count] of modelCounts(bar)) {
      if (count) detail.append(el("span", "", model + "  " + compact(count) + " · " + Math.round(count / amount * 100) + "%"));
    }
  }
  inspect(visible.find(bar => bar.label === (inspectedDates.get(inspectKey) ?? pinnedDates.get(inspectKey))));
  columns.addEventListener("mouseleave", () => {
    const focused = document.activeElement instanceof HTMLElement && columns.contains(document.activeElement) ? document.activeElement.dataset.focusId : undefined;
    inspect(visible.find(bar => bar.label === (focused ?? pinnedDates.get(inspectKey))));
  });
  const meta = el("div", "totals-meta muted");
  meta.append(el("span", "", (range === 12 ? "本机 · " : "") + (data?.settings.statisticsTimeZone === "local" ? "本地时区" : "UTC")));

  if (visible.length) card.append(chart, detail);
  else card.append(el("p", "muted small", hint));
  card.append(meta);
  return panelSection("history", card);
}

function visibleSnapshot() {
  if (!data?.snapshot || !allDevices || !data.settings.syncEnabled) return data?.snapshot;
  let merged = mergedSnapshots.get(data);
  if (!merged) {
    merged = mergedSnapshot(data.snapshot, data.remoteSnapshots);
    mergedSnapshots.set(data, merged);
  }
  return merged;
}
function sessionView(): HTMLElement {
  const main = el("main", "content");
  main.append(button(sessionReturnView === "sessions" ? "‹ 返回会话" : "‹ 返回面板", () => { view = sessionReturnView; render(); }, "back"));
  const session = sessionsFor(visibleSnapshot(), platform).find(s => sessionKey(s) === selectedSession);
  if (!session) { main.append(el("p", "notice", "该会话已不在当前统计中。")); return main; }
  main.append(el("h1", "detail-title", session.title || session.id),
    el("p", "muted small", names[platform] + " · " + dateTime(session.startedAtMs)), modelDetails(sessionModelDetails(session)));
  const actions = el("div", "detail-actions");
  actions.append(button("复制会话", () => copy(locator(session))));
  const launchLabel = ({
    codex: "在 Codex 中打开", claude: "打开 Claude Code 会话列表", antigravity: "在 Antigravity 中打开",
    zcode: "打开 ZCode", workbuddy: "打开 WorkBuddy", grok: undefined,
  })[platform];
  if (!session.deviceId && launchLabel) actions.append(button(launchLabel, () =>
    invoke("open_session", { platform: session.platform, sessionId: session.id })));
  const costSummary = el("div", "session-cost-summary");
  costSummary.append(el("span", "muted small", "会话费用"), el("strong", "cost", sessionCost(session)));
  main.append(actions, costSummary, tokenRows(session.tokens));
  if (session.deviceId) main.append(el("p", "notice", "来自 " + session.deviceName + " · 远端会话只读，同步数据不包含提示词、输出和本地路径。"));
  if (platform === "grok") main.append(el("p", "muted small", "可在 Grok Build 中使用 --resume 和会话 ID 恢复。"));
  session.requests.forEach((request, index) => {
    const turn = el("details", "turn");
    const summary = el("summary", "turn-summary");
    const heading = el("div", "turn-heading");
    const name = el("span");
    name.append(el("strong", "", "第 " + (index + 1) + " 轮"));
    if (request.serviceTier === "fast" || request.serviceTier === "mixed") name.append(el("span", "badge", request.serviceTier === "fast" ? "快速" : "混合"));
    heading.append(name, el("strong", "cost", requestCost(request)));
    const tps = throughput(request);
    const metrics = el("div", "turn-metrics muted small", compact(tokenTotal(request.tokens)) + " Token" + (tps ? " · " + (formatTPS(tps) ?? tps.toFixed(1) + " tok/s") : ""));
    summary.append(heading, metrics, modelDetails(requestModelDetails(request)), el("p", "preview", request.promptPreview || request.model));
    turn.append(summary);
    let loaded = false;
    turn.addEventListener("toggle", () => {
      if (turn.open && !loaded) {
        loaded = true;
        for (const physical of request.contributions?.length ? request.contributions : [request]) turn.append(requestRow(session, physical));
      }
    });
    main.append(turn);
  });
  return main;
}
function requestRow(session: Session, request: Request): HTMLElement {
  const row = el("div", "request");
  const meta = el("div", "request-meta");
  meta.append(el("span", "muted small", compact(tokenTotal(request.tokens)) + " Token · 首 Token " + formatFirstTokenTime(firstTokenTime(request))), el("strong", "cost small", requestCost(request)));
  row.append(el("strong", "small", (request.isSubagent ? request.agent || "子智能体" : "主智能体") + " · " + requestModelDetails(request).join("；")),
    meta, tokenRows(request.tokens));
  const actions = el("div", "detail-actions");
  actions.append(button("复制定位信息", () => copy(locator(session, request))));
  const details = el("div", "request-text");
  const load = button("查看完整请求", async () => {
    load.disabled = true; load.textContent = "正在读取…";
    try {
      const result = await invoke<{ prompt?: string; output?: string }>("request_detail", { platform: session.platform, sessionId: session.id, requestId: request.id });
      details.replaceChildren();
      for (const [title, text] of [["提示词", result.prompt], ["输出", result.output]]) {
        const heading = sectionTitle(title!);
        if (text) heading.append(button("复制", () => copy(text), "small"));
        details.append(heading, el("pre", "", text || "本地记录中未提供此内容。"));
      }
      load.remove();
    } catch (error) { load.textContent = "重试"; load.disabled = false; throw error; }
  });
  if (!session.deviceId) actions.append(load);
  row.append(actions, details); return row;
}

function settingsView(): HTMLElement {
  if (settingsDraft) return settingsDraft;
  const main = el("main", "content settings");
  main.append(button("‹ 返回面板", () => { view = "dashboard"; render(); }, "back"),
    el("h1", "", "设置"));
  if (!data) return main;
  const settings: Settings = {
    showZcode: false, showWorkbuddy: false, zcodeHome: "", workbuddyHome: "",
    statisticsTimeZone: "utc", taskbarTop: "todayTokens", taskbarBottom: "weeklyRemaining",
    taskbarSparkline: true, taskbarRotateModels: true, quotaPointer: "swallow",
    quotaPointerPosition: "orbit", quotaLineStyle: "thin", accentColor: "#478B76", checkForUpdates: true,
    ...data.settings,
  };
  const form = el("form");
  form.noValidate = true;
  const controls = new Map<keyof Settings, HTMLInputElement | HTMLSelectElement>();
  function settingsGroup(key: string, title: string, openByDefault = false) {
    const details = el("details", "settings-group");
    details.id = key;
    details.dataset.category = key;
    const summary = el("summary", "dash-summary");
    summary.append(el("h2", "", title));
    details.open = sectionOpen.get(key) ?? openByDefault;
    const fields = el("div", "settings-fields");
    details.append(summary, fields);
    form.append(details);
    return fields;
  }
  function field(key: keyof Settings, label: string, kind: "select" | "checkbox" | "text" | "color", options: Array<[string, string]> = [], parent = group) {
    const row = el("label", "field");
    const title = el("span", "", label);
    let input: HTMLInputElement | HTMLSelectElement;
    if (kind === "select") {
      input = el("select");
      for (const [value, name] of options) {
        const option = el("option", "", name); option.value = value; input.append(option);
      }
      input.value = String(settings[key]);
    } else {
      input = el("input"); input.type = kind;
      if (kind === "checkbox") {
        input.checked = Boolean(settings[key]);
        row.classList.add("check-field");
      } else {
        input.value = String(settings[key] ?? "");
        if (kind === "text") input.placeholder = ["syncEndpoint", "syncDeviceName"].includes(key) ? "" : "自动检测";
        input.spellcheck = false;
      }
    }
    input.name = key;
    controls.set(key, input); row.append(title, input); parent.append(row);
    return input;
  }
  function choices(values: number[], current: number, text: (value: number) => string): Array<[string, string]> {
    const options: Array<[string, string]> = values.map(value => [String(value), text(value)]);
    if (!values.includes(current)) options.push([String(current), "自定义 · " + text(current)]);
    return options;
  }
  let group = settingsGroup("settings-appearance", "外观");
  appearancePage = appearanceSettings(() => appearance, changeAppearance, () => darkMode.matches, classicAppearance);
  group.append(appearancePage.content);
  field("theme", "经典皮肤的明暗", "select", [["system", "跟随系统"], ["dark", "深色"], ["light", "浅色"]]);
  field("accentColor", "经典皮肤的强调色", "color");

  group = settingsGroup("settings-display", "显示与刷新", true);
  field("statisticsTimeZone", "统计时区", "select", [["utc", "UTC"], ["local", "本地时区"]]);
  field("refreshSeconds", "活动刷新间隔", "select", choices([1, 2, 5, 10, 30, 60, 120, 300, 600, 900, 1800, 3600],
    settings.refreshSeconds, value => value % 60 === 0 ? value / 60 + " 分钟" : value + " 秒"));
  field("recentLimit", "最近会话数量", "select", choices([3, 5, 10], settings.recentLimit, value => value + " 条"));
  field("usesWeekdayWeeklyPacing", "按工作日推进周额度基准", "checkbox");
  field("autostart", "登录 Windows 后在托盘启动", "checkbox");

  group = settingsGroup("settings-layout", "面板布局");
  field("quotaPointer", "额度指针", "select", [["swallow", "折纸燕"], ["nib", "钢笔尖"]]);
  field("quotaPointerPosition", "指针位置", "select", [["orbit", "沿外环"], ["center", "从圆心出发"]]);
  field("quotaLineStyle", "指针线条", "select", [["thin", "细线"], ["thick", "粗线"]]);
  const layout = sectionEditor(settings.sections ?? defaultSections);
  group.append(el("p", "muted small", "勾选要显示的区块。用箭头或 Alt 加方向键调整顺序。"), layout.list);

  group = settingsGroup("settings-platforms", "平台与数据目录", true);
  for (const provider of platformList) {
    const row = el("div", "platform-fields");
    group.append(row);
    if (provider === "codex") {
      const caption = el("div", "platform-settings-caption");
      caption.append(el("span", "", names[provider]), el("span", "muted small", "默认启用"));
      row.append(caption);
    } else {
      field(platformSettings[provider], "显示 " + names[provider], "checkbox", [], row);
    }
    field((provider + "Home") as keyof Settings, names[provider] + " 数据目录", "text", [], row);
    if (provider === "codex") field("codexBinary", "Codex 可执行文件（.exe）", "text", [], row);
  }
  group.append(el("p", "muted small", "留空时从对应客户端的环境变量或当前用户目录读取。"));

  group = settingsGroup("settings-taskbar", "任务栏读数", true);
  field("taskbarEnabled", "在任务栏显示用量", "checkbox");
  const providers: Array<[string, string]> = platformList.map(provider => [provider, names[provider]]);
  providers.push(["all", "全部已启用平台"]);
  field("taskbarPlatform", "显示平台", "select", providers);
  field("taskbarPosition", "优先位置", "select", [["right", "靠近通知区域"], ["left", "任务栏左侧空位"]]);
  const top = field("taskbarTop", "上行指标", "select", taskbarMetrics);
  const bottom = field("taskbarBottom", "下行指标", "select", taskbarMetrics);
  function validateRows() {
    bottom.setCustomValidity(top.value === "hidden" && bottom.value === "hidden" ? "请保留至少一行任务栏指标。" : "");
  }
  top.addEventListener("change", validateRows);
  bottom.addEventListener("change", validateRows);
  field("taskbarSparkline", "显示速率小折线", "checkbox");
  field("taskbarRotateModels", "轮播速率模型", "checkbox");
  group.append(el("p", "muted small", "使用默认指标时，WorkBuddy 显示剩余积分与最近生成速率。点击任务栏平台可展开或收起面板。"));
  const taskbarStatus = el("p", "muted small", "正在检查任务栏…");
  taskbarStatus.dataset.taskbarStatus = "";
  group.append(taskbarStatus);

  group = settingsGroup("settings-sync", "多设备同步");
  field("syncEnabled", "同步脱敏后的活动统计", "checkbox");
  field("syncEndpoint", "HTTPS 服务地址", "text");
  field("syncDeviceName", "本机设备名称", "text");
  const tokenLabel = el("label", "field");
  const tokenInput = el("input"); tokenInput.type = "password";
  tokenInput.autocomplete = "new-password"; tokenInput.placeholder = "留空保留已保存的令牌";
  tokenLabel.append(el("span", "", "设备访问令牌"), tokenInput);
  const syncStatus = el("p", "muted small", data.syncStatus);
  syncStatus.dataset.settingStatus = "syncStatus";
  group.append(tokenLabel, el("p", "muted small", "同步服务接收脱敏后的活动统计。访问令牌由 Windows DPAPI 加密保存。"), syncStatus);

  group = settingsGroup("settings-pricing", "自定义价格");
  const pricing = pricingEditor(settings.customPricing ?? [], data.snapshot?.pricingModels ?? []);
  group.append(pricing.content);

  group = settingsGroup("settings-memory", "Codex 记忆用量");
  field("memoryEnabled", "接收本机记忆用量指标", "checkbox");
  const memoryStatus = el("p", "muted small", data.memoryStatus);
  memoryStatus.dataset.settingStatus = "memoryStatus";
  group.append(el("p", "muted small", "在 Codex 配置 OTLP/HTTP JSON 指标导出，接收地址为 http://127.0.0.1:4318/v1/metrics。"), memoryStatus);
  group = settingsGroup("settings-updates", "软件更新");
  field("checkForUpdates", "自动检查更新", "checkbox");
  const check = button("检查更新", async () => {
    check.disabled = true;
    try { await invoke("check_for_updates"); }
    finally { check.disabled = false; }
  }, "small");
  const updateStatus = el("p", "muted small");
  updateStatus.dataset.updateStatus = "";
  updateStatus.setAttribute("role", "status");
  const updateRelease = el("div");
  updateRelease.dataset.updateRelease = "";
  group.append(check, updateStatus, updateRelease);

  const save = el("button", "primary", "保存设置"); save.type = "submit";
  const navigation = organizeSettings(form, sectionOpen);
  form.querySelector(".settings-pages")!.append(save);
  settingsNavigation = navigation;
  form.addEventListener("submit", async event => {
    event.preventDefault();
    validateRows();
    if (!bottom.validity.valid) {
      navigation.reveal(bottom.closest("details")!);
      bottom.reportValidity();
      return;
    }
    const customPricing = pricing.collect();
    if (!customPricing) {
      navigation.reveal(pricing.content.closest("details")!);
      pricing.collect();
      return;
    }
    save.disabled = true;
    save.textContent = "保存中…";
    try {
      const submitted = { ...data!.settings, customPricing, sections: layout.sections() };
      for (const [key, control] of controls) {
        const value = control instanceof HTMLInputElement && control.type === "checkbox" ? control.checked
          : typeof settings[key] === "number" ? Number(control.value) : control.value.trim();
        Object.assign(submitted, { [key]: value });
      }
      await invoke("save_settings", { settings: submitted, syncToken: tokenInput.value || null });
      tokenInput.value = "";
      settingsDraft = undefined;
      settingsNavigation = undefined;
      appearancePage = undefined;
      view = "dashboard"; render(); notify("设置已保存");
    } catch (error) {
      notify(error);
      save.disabled = false;
      save.textContent = "保存设置";
    }
  });
  main.append(form);
  settingsDraft = main;
  return main;
}

function renderFooter() {
  const status = data?.refreshing ? "正在刷新…" : age(data?.snapshot?.generatedAtMs);
  if (footerStatus.textContent !== status) footerStatus.textContent = status;
  refreshButton.disabled = data?.refreshing ?? true;
}
const footer = el("footer", "statusbar");
const footerStatus = el("span", "muted small");
footerStatus.setAttribute("role", "status");
const refreshButton = button("↻  刷新", () => invoke("refresh_dashboard"), "refresh");
footer.append(footerStatus, refreshButton);

function reconcilePanels(main: HTMLElement, panels: HTMLElement[]) {
  const existing = new Map(Array.from(main.children, child => [(child as HTMLElement).dataset.panel, child as HTMLElement]));
  const wanted = new Set(panels.map(panel => panel.dataset.panel));
  for (const [id, node] of existing) if (!wanted.has(id)) node.remove();
  panels.forEach((candidate, index) => {
    const prior = existing.get(candidate.dataset.panel);
    let node = candidate;
    const focus = document.activeElement instanceof HTMLElement && prior?.contains(document.activeElement)
      ? document.activeElement.dataset.focusId : undefined;
    if (prior?.matches(".device-scope") && focus === "scope") {
      // Native select popups close if their owner element is replaced.
      const label = prior.querySelector("span");
      if (label) label.textContent = candidate.querySelector("span")?.textContent ?? "";
      node = prior;
    } else if (prior && (prior === candidate || prior.isEqualNode(candidate))) {
      node = prior;
    } else if (prior) {
      if (prior instanceof HTMLDetailsElement && node instanceof HTMLDetailsElement) node.open = prior.open;
      for (const nested of node.querySelectorAll<HTMLDetailsElement>("details[data-panel-state]")) {
        const old = prior.querySelector<HTMLDetailsElement>("details[data-panel-state='" + nested.dataset.panelState + "']");
        if (old) nested.open = old.open;
      }
      prior.replaceWith(node);
      if (focus) {
        const target = Array.from(node.querySelectorAll<HTMLElement>("[data-focus-id]"))
          .find(control => control.dataset.focusId === focus);
        target?.focus({ preventScroll: true });
      }
    }
    if (main.children[index] !== node) main.insertBefore(node, main.children[index] ?? null);
  });
}

function render() {
  stopYearReload();
  if (!enabledPlatforms(data?.settings).includes(platform)) platform = "codex";
  updateAppearance();
  document.documentElement.dataset.provider = platform;
  const current = app.querySelector("main");
  const changingPage = renderedView !== view || view !== "settings" && renderedPlatform !== platform || !current;
  if ((renderedView === "settings") !== (view === "settings")) fitSettingsWindow(view === "settings");
  if (changingPage && current && renderedView && renderedPlatform) {
    scrollPositions.set(renderedView + ":" + renderedPlatform, current.scrollTop);
  }
  if (!footer.isConnected) app.append(header(), footer);
  const settingsReady = view === "settings" && data && !current?.querySelector("form");
  if (view === "dashboard") {
    const main = renderedView === "dashboard" && current ? current : el("main", "content dashboard");
    reconcilePanels(main, dashboard());
    if (main !== current) {
      current?.remove();
      app.insertBefore(main, footer);
    }
  } else if (changingPage || settingsReady) {
    const main = view === "settings" ? settingsView() : view === "session" ? sessionView() : sessionsView();
    current?.remove();
    app.insertBefore(main, footer);
    if (view === "settings") void refreshTaskbarStatus();
  }
  if (changingPage) {
    const next = app.querySelector("main");
    next?.scrollTo(0, view === "session" ? 0 : scrollPositions.get(view + ":" + platform) ?? 0);
    if (view !== "session" && renderedView === "session" && selectedSession) {
      Array.from(next?.querySelectorAll<HTMLElement>(".session-row") ?? [])
        .find(row => row.dataset.focusId === selectedSession)?.focus({ preventScroll: true });
    }
  }
  creditsPanel?.setOpen(panelOpen && view === "dashboard" && platform === "workbuddy" && creditsPanel.section.isConnected);
  renderedView = view;
  renderedPlatform = platform;
  renderFooter();
  if (view === "settings") updateSettingsStatus();
}

function update(next: Dashboard) {
  dashboardGeneration++;
  data = next;
  updateAppearance();
  allDevices = next.settings.syncEnabled && (next.settings.syncAllDevices ?? true);
  if (view === "dashboard" || view === "settings" && !app.querySelector("form")) render();
  else {
    renderFooter();
    if (view === "settings") updateSettingsStatus();
  }
}
window.addEventListener("keydown", event => {
  if (event.ctrlKey && event.key.toLowerCase() === "r") { event.preventDefault(); void invoke("refresh_dashboard"); }
  if (event.ctrlKey && event.key === ",") { event.preventDefault(); view = "settings"; render(); }
  if (event.key === "Escape") {
    if (view !== "dashboard") { view = view === "session" ? sessionReturnView : "dashboard"; render(); }
    else void hidePanel().catch(notify);
  }
});
async function hidePanel() {
  if (panelClosing) return;
  let closing: Animation | undefined;
  if (!reducedMotion.matches && panelOpen && !document.hidden) {
    panelMotion?.cancel();
    closing = app.animate([
      { opacity: 1, transform: "translateY(0)" },
      { opacity: 0, transform: "translateY(5px)" },
    ], { duration: 120, easing: "ease-in", fill: "forwards" });
    panelMotion = closing;
    panelClosing = true;
    await closing.finished.catch(() => {});
    if (panelMotion !== closing) return;
  }
  try {
    await invoke("hide_panel");
  } finally {
    if (closing && panelMotion === closing) {
      closing.cancel();
      panelMotion = undefined;
      panelClosing = false;
    }
  }
}
function setPanelOpen(open: boolean, origin?: PanelEntryOrigin | null) {
  const needsEntry = !panelOpen;
  panelOpen = open;
  app.dataset.panelOpen = String(open);
  if (panelClosing) {
    panelMotion?.cancel();
    panelMotion = undefined;
    panelClosing = false;
  }
  if (!open) {
    panelMotion?.cancel();
    panelMotion = undefined;
    skinMotion?.cancel();
    stopYearReload();
  } else if (needsEntry && origin && !reducedMotion.matches) {
    const transformOrigin = origin.map(value => `${value * 100}%`).join(" ");
    panelMotion = app.animate([
      { opacity: .3, transform: "scale(.38)", transformOrigin },
      { opacity: 1, transform: "scale(1)", transformOrigin },
    ], { duration: 205, easing: "cubic-bezier(.2,.75,.25,1)", fill: "backwards" });
  }
  creditsPanel?.setOpen(open && view === "dashboard" && platform === "workbuddy" && creditsPanel.section.isConnected);
}
function panelHidden() {
  setPanelOpen(false);
  if (view === "settings") { view = "dashboard"; render(); }
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    panelMotion?.cancel();
    skinMotion?.cancel();
    stopYearReload();
    creditsPanel?.setOpen(false);
  } else {
    creditsPanel?.setOpen(panelOpen && view === "dashboard" && platform === "workbuddy" && creditsPanel.section.isConnected);
    if (panelOpen && view === "dashboard" && chartRange === 12) render();
  }
});
window.addEventListener("pagehide", () => setPanelOpen(false));
async function start() {
  appearance = await invoke<unknown>("get_appearance").then(readAppearance).catch(error => {
    notify(error);
    return defaultAppearance;
  });
  render();

  async function consumeSettingsRequest() {
    if (await invoke<boolean>("consume_settings_request") && view !== "settings") {
      view = "settings";
      render();
    }
  }
  await listen("open-settings", () => { void consumeSettingsRequest().catch(notify); });
  await listen<Dashboard>("dashboard-updated", event => update(event.payload));
  await listen<Platform>("open-platform", event => {
    platform = event.payload; view = "dashboard"; allDevices = !!data?.settings.syncEnabled && (data.settings.syncAllDevices ?? true); render();
  });
  async function readDashboard() {
    const generation = dashboardGeneration;
    const current = await invoke<Dashboard>("get_dashboard");
    if (generation === dashboardGeneration) update(current);
  }
  await listen("panel-closed", () => {
    panelLifecycleEvent = true;
    panelHidden();
  });
  await listen<PanelEntryOrigin | null>("panel-opened", async event => {
    panelLifecycleEvent = true;
    setPanelOpen(true, event.payload);
    await readDashboard().catch(notify);
    if (!data?.refreshing && (!data?.snapshot || Date.now() - data.snapshot.generatedAtMs > 60000)) void invoke("refresh_dashboard");
  });
  platform = await invoke<Platform>("get_active_platform");
  await readDashboard();
  await consumeSettingsRequest().catch(notify);
  if (data && view === "dashboard") render();
  const open = await getCurrentWindow().isVisible().catch(() => false);
  if (!panelLifecycleEvent) setPanelOpen(open);
}
void start().catch(error => {
  app.removeAttribute("data-panel-open");
  app.append(el("p", "notice error", "应用初始化失败：" + String(error)));
});
