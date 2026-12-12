import { invoke } from "@tauri-apps/api/core";
import { el } from "./dom";
import { dateKey, type Dashboard } from "./model";
import { planBadge } from "./quota-view";
import { createSandMotion, type SandFrame } from "./sand-motion";
import { staticSandFrame } from "./sand-static";
import { createSandRenderer } from "./sand-render";
import { faceWipe, sandLeaders } from "./sand-visuals";
import {
  createCreditPairing, creditAmount, creditColor, creditDates, creditGroupName, creditPercent, creditSources,
  currentCredit, sameCreditScope, sandCounts, todayCredit, type CreditDay, type CreditSource, type SandCounts, type WorkBuddyCredits,
} from "./workbuddy";

function number(value: string, className = "") {
  const node = el("span", "wb-number " + className);
  const [integer, decimal] = value.split(".");
  node.append(document.createTextNode(integer));
  if (decimal) node.append(el("span", "wb-fraction", "." + decimal));
  return node;
}

function formatTime(ms: number, timeZone?: string, year = false) {
  const options = { year: year ? "numeric" : undefined, month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" } as const;
  try {
    return new Intl.DateTimeFormat("zh-CN", { ...options, timeZone: timeZone === "local" ? undefined : timeZone }).format(ms);
  } catch {
    return new Intl.DateTimeFormat("zh-CN", options).format(ms);
  }
}

function ledgerDates(credit: WorkBuddyCredits, now: number) {
  let today: string;
  try { today = dateKey(now, credit.timeZone === "local" ? Intl.DateTimeFormat().resolvedOptions().timeZone : credit.timeZone); }
  catch { today = credit.days.at(-1)?.date ?? dateKey(now); }
  const end = Date.parse(today + "T00:00:00Z");
  const known = new Map(credit.days.map(day => [day.date, day]));
  const days = Array.from({ length: 7 }, (_, index): CreditDay => {
    const date = new Date(end - (6 - index) * 86_400_000).toISOString().slice(0, 10);
    return known.get(date) ?? { date, startMs: 0, amount: null, coverage: "unknown" };
  });
  return { days, today };
}

function dot(color: readonly number[]) {
  const node = el("i", "wb-source-dot");
  node.style.backgroundColor = "rgb(" + color.map(Math.round).join(", ") + ")";
  return node;
}

export function createWorkBuddyPanel(notify: (error: unknown) => void) {
  const section = el("details", "card dash-section workbuddy-section");
  section.dataset.panel = "credits";
  section.open = true;
  const summary = el("summary", "dash-summary");
  summary.append(el("h2", "", "积分用量"));
  const headerInfo = el("span", "quota-info muted small");
  summary.append(headerInfo);
  const body = el("div", "dash-body workbuddy-body");
  const controls = el("div", "wb-controls");
  function action(label: string, command: string) {
    const button = el("button", "small", label);
    button.type = "button";
    button.addEventListener("click", () => {
      if (button.disabled) return;
      button.disabled = true;
      void invoke(command).catch(notify).finally(() => { button.disabled = loading; });
    });
    return button;
  }
  const connect = action("连接 WorkBuddy 官网", "connect_workbuddy");
  const refresh = action("刷新积分", "refresh_workbuddy");
  const disconnect = action("断开连接", "disconnect_workbuddy");
  const status = el("p", "muted small wb-status");
  status.setAttribute("role", "status");
  const empty = el("p", "muted small wb-empty");
  controls.append(connect, refresh, disconnect);
  const details = el("div");
  details.hidden = true;
  const scene = el("div", "wb-scene");
  const glass = el("button", "wb-hourglass");
  glass.type = "button";
  glass.setAttribute("aria-label", "轻碰积分沙漏");
  glass.title = "轻碰沙漏，让沙面轻颤";
  const canvas = el("canvas");
  canvas.width = 208;
  canvas.height = 256;
  canvas.setAttribute("aria-hidden", "true");
  glass.append(canvas);
  const face = el("button", "wb-face");
  face.type = "button";
  const ink = el("div", "wb-face-ink");
  const total = el("div", "wb-total");
  const parts = el("div", "wb-composition");
  parts.hidden = true;
  const faceHint = el("span", "wb-face-hint muted", "›");
  faceHint.setAttribute("aria-hidden", "true");
  ink.append(total, parts);
  face.append(ink, faceHint);
  const spent = el("div", "wb-spent");
  const readouts = el("div", "wb-readouts");
  readouts.append(face, spent);
  scene.append(glass, readouts);
  const leaders = sandLeaders(scene, canvas, face, spent);
  scene.append(leaders.layer);
  const expiry = el("div", "muted small wb-expiry");
  const ledger = el("div", "wb-ledger");
  const groups = el("details", "wb-groups");
  const groupSummary = el("summary", "quota-reset-summary");
  groupSummary.append(el("span", "", "积分来源与到期时间"));
  const groupRows = el("div", "wb-group-rows");
  groups.append(groupSummary, groupRows);
  const sandStatus = el("p", "muted small wb-sand-status");
  sandStatus.setAttribute("role", "status");
  details.append(scene, sandStatus, expiry, ledger, groups);
  body.append(controls, status, empty, details);
  section.append(summary, body);

  let loading = false;
  let connected = false;
  let sourceRows: CreditSource[] = [];
  let screenOpen = false;
  let onscreen = false;
  let openedAt: number | undefined;
  let latest: WorkBuddyCredits | undefined;
  let drawing: SandFrame | undefined;
  let fallback: SandFrame | undefined;
  let fallbackKey: string | undefined;
  let physicsUnavailable = false;
  let useFallback = false;
  let quantities: SandCounts | undefined;
  let previewTimer: ReturnType<typeof setTimeout> | undefined;
  let previewedPending = false;
  const pairing = createCreditPairing();
  let showingParts = false;
  let enter = true;
  let headerKey = "", creditKey = "", appearanceKey = "", accountScope: string | undefined;
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)");
  const systemDark = matchMedia("(prefers-color-scheme: dark)");
  const drawSand = createSandRenderer(canvas);
  const wipe = faceWipe(ink, show => {
    parts.hidden = !show;
    total.hidden = show;
    if (faceHint.textContent !== (show ? "‹" : "›")) faceHint.textContent = show ? "‹" : "›";
  });
  const motion = createSandMotion(request => invoke<ArrayBuffer>("sand_frame", { request }), frame => {
    if (openedAt === undefined) return;
    sandStatus.textContent = "";
    physicsUnavailable = false;
    useFallback = false;
    drawing = frame;
    paint();
  }, () => {
    if (openedAt === undefined) return;
    physicsUnavailable = true;
    sandStatus.textContent = "沙漏暂用静态显示，轻碰可重试。";
    if (!drawing && latest) {
      showStatic(sandCounts(latest, Date.now()));
      useFallback = true;
    }
    paint();
  });

  function dark() {
    const theme = document.documentElement.dataset.theme;
    return theme === "dark" || theme !== "light" && systemDark.matches;
  }
  function partial() {
    const day = latest && todayCredit(latest, Date.now());
    return day?.coverage === "partial" && (day.amount ?? 0) > 0;
  }
  function paint() {
    if (details.hidden) return;
    const anchors = drawSand(useFallback ? fallback : drawing ?? fallback, sourceRows, dark(), partial());
    leaders.update(anchors, enter && !reduceMotion.matches && openedAt !== undefined);
    if (anchors.upper || anchors.lower) enter = false;
  }
  function clearPreview() {
    clearTimeout(previewTimer);
    previewTimer = undefined;
    previewedPending = false;
  }
  function showStatic(target: SandCounts) {
    const key = target.upperCount + ":" + target.lowerCount;
    if (key !== fallbackKey) {
      fallback = staticSandFrame(target);
      fallbackKey = key;
    }
  }
  function setShowingParts(value: boolean, animated: boolean) {
    showingParts = value && sourceRows.length > 0;
    wipe.set(showingParts, animated && !reduceMotion.matches && openedAt !== undefined);
    const description = showingParts
      ? "积分构成，切回总额。" + sourceRows.map(source => source.name + " " + creditAmount(source.amount) + " 积分，占 " + creditPercent(source.fraction)).join("；")
      : (latest && currentCredit(latest, Date.now()) && connected ? "可用余额 " : "上次采样余额 ") + creditAmount(latest?.remaining) + " 积分";
    face.setAttribute("aria-label", description);
    face.setAttribute("aria-pressed", String(showingParts));
    face.title = !sourceRows.length ? "暂无可核实的积分构成" : showingParts ? "点击切回总额" : "点击查看各来源的余额和占比";
  }
  function settle(next: WorkBuddyCredits, now: number, before?: WorkBuddyCredits) {
    const target = sandCounts(next, now);
    if (!drawing) showStatic(target);
    if (openedAt === undefined) return;
    const shown = quantities;
    const changed = shown?.upperCount !== target.upperCount || shown?.lowerCount !== target.lowerCount;
    quantities = target;
    if (physicsUnavailable) {
      if (!drawing || changed) {
        showStatic(target);
        useFallback = true;
      }
      paint();
      return;
    }
    const from = before && sandCounts(before, now);
    if (from && from.upperCount + from.lowerCount === target.upperCount + target.lowerCount && from.lowerCount < target.lowerCount) {
      if (shown?.lowerCount !== from.lowerCount || shown?.upperCount !== from.upperCount) motion.still(from);
      motion.flow(from, target);
    } else if (changed) {
      motion.still(target);
    } else {
      paint();
    }
  }
  function observe(next: WorkBuddyCredits, now: number) {
    const eligible = !reduceMotion.matches && connected ? openedAt : undefined;
    const result = pairing.observe(next, eligible, now);
    if (result.motion === "wait") {
      if (!previewedPending && previewTimer === undefined) {
        previewTimer = setTimeout(() => {
          previewTimer = undefined;
          previewedPending = true;
          if (latest) settle(latest, Date.now());
        }, 2000);
      }
      return;
    }
    clearPreview();
    settle(next, now, result.motion === "flow" ? result.before : undefined);
  }
  function suspend(resetFace = false) {
    openedAt = undefined;
    quantities = undefined;
    clearPreview();
    pairing.reset();
    physicsUnavailable = false;
    leaders.stop();
    motion.release();
    if (resetFace && showingParts) setShowingParts(false, false);
    else wipe.set(showingParts, false);
  }
  function checkActivity() {
    const active = screenOpen && onscreen && section.open && section.isConnected && !document.hidden && !!latest;
    if (!active) {
      if (openedAt !== undefined) suspend();
      return;
    }
    if (openedAt === undefined && latest) {
      openedAt = Date.now();
      pairing.reset(latest);
      settle(latest, openedAt);
    }
  }

  glass.addEventListener("click", () => {
    if (openedAt === undefined || !latest) return;
    if (physicsUnavailable) {
      physicsUnavailable = false;
      quantities = undefined;
      motion.release();
      settle(latest, Date.now());
    }
    if (!reduceMotion.matches) motion.tap();
  });
  face.addEventListener("click", () => {
    if (!sourceRows.length) return;
    setShowingParts(!showingParts, true);
    if (!reduceMotion.matches && openedAt !== undefined) motion.tap();
  });
  section.addEventListener("toggle", checkActivity);
  new IntersectionObserver(entries => {
    onscreen = entries.at(-1)?.isIntersecting ?? false;
    checkActivity();
  }).observe(canvas);
  new ResizeObserver(() => { if (openedAt !== undefined) leaders.refresh(); }).observe(scene);
  reduceMotion.addEventListener("change", () => {
    suspend();
    checkActivity();
  });
  systemDark.addEventListener("change", paint);

  function showCredit(credit: WorkBuddyCredits, now: number) {
    const day = todayCredit(credit, now);
    const current = currentCredit(credit, now);
    sourceRows = creditSources(credit);
    if (!sourceRows.length && showingParts) setShowingParts(false, false);
    face.disabled = !sourceRows.length;
    face.title = !sourceRows.length ? "暂无可核实的积分构成" : showingParts ? "点击切回总额" : "点击查看各来源的余额和占比";
    faceHint.hidden = !sourceRows.length;
    face.style.setProperty("--face-height", sourceRows.length > 3 ? Math.ceil(sourceRows.length / 3) * 25 + "px" : "43px");
    total.replaceChildren(el("span", "muted", current && connected ? "可用余额" : "上次采样余额"),
      number(creditAmount(credit.remaining), "wb-total-number"), el("span", "muted", "积分"));
    parts.classList.toggle("compact", sourceRows.length > 3);
    parts.replaceChildren(...sourceRows.map(source => {
      const entry = el("div", "wb-part");
      const name = el("span", "wb-part-name muted");
      name.append(dot(source.color), document.createTextNode(source.label));
      const values = el("div", "wb-part-values");
      values.append(number(creditAmount(source.amount)), number(creditPercent(source.fraction), "wb-part-percent muted"));
      entry.title = source.name + " · " + creditAmount(source.amount) + " 积分 · " + creditPercent(source.fraction);
      entry.append(name, values);
      return entry;
    }));
    face.setAttribute("aria-label", showingParts ? "积分构成，切回总额。" + sourceRows.map(source =>
      source.name + " " + creditAmount(source.amount) + " 积分，占 " + creditPercent(source.fraction)).join("；")
      : (current && connected ? "可用余额 " : "上次采样余额 ") + creditAmount(credit.remaining) + " 积分");
    face.setAttribute("aria-pressed", String(showingParts));
    spent.replaceChildren(el("span", "muted", day?.coverage === "partial" ? "今日消耗（部分）" : "今日消耗"),
      number(creditAmount(day?.coverage === "unknown" ? null : day?.amount), "wb-spent-number"));
    if (day?.coverage !== "unknown" && day?.amount != null) spent.append(el("span", "muted", "积分"));
    spent.title = "按统计时区归日的官网扣费";
    const dates = creditDates(credit.groups, now);
    expiry.replaceChildren();
    if (dates.expiry) expiry.append(el("p", "", creditGroupName(dates.expiry.name) + " · 最近到期 " + formatTime(dates.expiry.expiresAtMs!, credit.timeZone)));
    if (dates.refresh) {
      const label = dates.refresh.dateLabel?.includes("续订") ? "下次续订 " : "下次刷新 ";
      expiry.append(el("p", "", creditGroupName(dates.refresh.name) + " · " + label + formatTime(dates.refresh.expiresAtMs!, credit.timeZone)));
    }
    expiry.hidden = !expiry.childElementCount;

    const { days, today } = ledgerDates(credit, now);
    const ledgerHead = el("div", "section-title");
    ledgerHead.append(el("h3", "", "近 7 天积分消耗"), el("span", "muted small", "官网账单 · " + (credit.timeZone === "GMT" ? "UTC" : credit.timeZone)));
    const cells = el("div", "wb-ledger-days");
    for (const day of days) {
      const cell = el("div", "wb-ledger-day" + (day.date === today ? " current" : ""));
      const partial = day.coverage === "partial";
      const value = creditAmount(day.coverage === "unknown" ? null : day.amount);
      const shortDate = day.date.slice(5).replace("-", "/");
      const abbr = el("span", "muted", shortDate + (partial ? "*" : ""));
      cell.append(abbr, number(value, value === "—" ? "muted" : ""));
      cell.setAttribute("role", "group");
      cell.title = (day.date === today ? "今日 " : "") + day.date + " · " + (value === "—" ? "缺少账单记录" : value + " 积分")
        + (partial ? " · 仅覆盖部分时段" : "");
      cell.setAttribute("aria-label", cell.title);
      cells.append(cell);
    }
    const ledgerMeta = el("div", "wb-ledger-meta muted");
    const cutoff = credit.ledgerAsOfMs == null ? "官网账单待获取" : (day?.amount == null ? "账单截至 " : "今日累计至 ") + formatTime(credit.ledgerAsOfMs, credit.timeZone, true);
    ledgerMeta.append(el("span", "", cutoff));
    if (credit.ledgerAsOfMs != null) {
      const labels = [days.some(day => day.coverage === "partial") ? "* 部分覆盖" : "",
        days.some(day => day.coverage === "unknown" || day.amount == null) ? "— 缺少记录" : ""].filter(Boolean);
      if (labels.length) ledgerMeta.append(el("span", "", labels.join(" · ")));
    }
    ledger.replaceChildren(ledgerHead, cells, ledgerMeta);

    groups.hidden = credit.groups.length === 0;
    groupRows.replaceChildren(...[...credit.groups].sort((a, b) => Number(b.remaining > 0) - Number(a.remaining > 0)).map(group => {
      const name = creditGroupName(group.name);
      const row = el("div", "wb-group");
      const label = el("div");
      label.append(el("span", "", name));
      if (group.expiresAtMs != null || group.dateLabel) {
        label.append(el("p", "muted", [group.dateLabel, group.expiresAtMs != null ? formatTime(group.expiresAtMs, credit.timeZone) : null].filter(Boolean).join(" ")));
      }
      row.append(dot(creditColor(name)), label, number(creditAmount(group.remaining)));
      return row;
    }));
  }

  return {
    section,
    setOpen(open: boolean) {
      if (screenOpen === open) return;
      screenOpen = open;
      if (open) {
        enter = true;
        checkActivity();
      } else {
        suspend(true);
      }
    },
    update(dashboard: Dashboard | undefined) {
      connected = dashboard?.workbuddyConnected ?? false;
      loading = dashboard?.workbuddyLoading ?? false;
      const message = dashboard?.workbuddyStatus ?? "";
      if (status.textContent !== message) status.textContent = message;
      status.hidden = !message;
      connect.textContent = connected ? "重新连接" : "连接 WorkBuddy 官网";
      for (const control of [connect, refresh, disconnect]) control.disabled = loading;
      refresh.hidden = disconnect.hidden = !connected;
      const credit = dashboard?.credits ?? undefined;
      const now = Date.now();
      const caption = credit ? (connected ? "采样 " : "上次采样 ") + formatTime(credit.sampledAtMs, credit.timeZone) : (loading ? "读取中…" : connected ? "" : "待连接");
      const nextHeader = JSON.stringify([caption, credit?.planType]);
      if (nextHeader !== headerKey) {
        const badge = planBadge(credit?.planType);
        headerInfo.replaceChildren(...(badge ? [badge] : []), document.createTextNode(caption));
        headerKey = nextHeader;
      }
      details.hidden = !credit;
      empty.hidden = !!credit;
      empty.textContent = loading ? "正在读取积分余额…" : connected ? "等待积分余额" : "连接后可查看余额和官网账单。";
      if (credit?.accountScope !== accountScope || credit && latest && !sameCreditScope(latest, credit)) {
        suspend(true);
        enter = true;
        drawing = undefined;
        fallback = undefined;
        fallbackKey = undefined;
        useFallback = false;
        accountScope = credit?.accountScope;
        groups.open = false;
        drawSand(undefined, [], dark(), false);
        leaders.clear();
      }
      latest = credit;
      if (!credit) {
        suspend(true);
        drawing = undefined;
        fallback = undefined;
        fallbackKey = undefined;
        creditKey = "";
        return;
      }
      const nextKey = JSON.stringify([credit, connected, ledgerDates(credit, now).today]);
      const appearance = String(dark());
      if (creditKey !== nextKey) {
        creditKey = nextKey;
        showCredit(credit, now);
        checkActivity();
        observe(credit, now);
        if (!drawing) paint();
      }
      if (appearanceKey !== appearance) {
        appearanceKey = appearance;
        paint();
      }
    },
  };
}
