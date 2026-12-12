import { el, svg } from "./dom";
import { dateKey, quotaPaceComparison, remainingPercent, weeklyPacing, type Quota, type QuotaWindow, type Settings } from "./model";

const colors = ["#4389da", "#34aaac", "#77a759", "#dab14d", "#df8750", "#d66d9c", "#9586dd"];
const center = 68, outer = 45, inner = 28;

function observedPercent(window?: QuotaWindow | null) {
  return window && window.usageKnown !== false && Number.isFinite(window.usedPercent) ? 100 - remainingPercent(window) : undefined;
}

function formatTime(ms: number) {
  return new Date(ms).toLocaleString("zh-CN", { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
}

export function planBadge(plan?: string | null): HTMLElement | undefined {
  if (!plan?.trim()) return undefined;
  const short = /\bpro\b/i.test(plan) ? "PRO" : /\bplus\b/i.test(plan) ? "PLUS" : plan.trim();
  const badge = el("span", "plan-badge", short);
  badge.title = plan;
  return badge;
}

function pointer(pace: number, settings: Settings) {
  const orbit = settings.quotaPointerPosition !== "center";
  const swallow = settings.quotaPointer !== "nib";
  const group = svg("g", { transform: "translate(" + center + " " + center + ") rotate(" + pace * 3.6 + ")" });
  const shape = svg("g", { transform: orbit ? "translate(0 -" + (swallow ? 56.5 : 52) + ")" : "",
    class: "quota-pointer", "stroke-width": settings.quotaLineStyle === "thick" ? 1.6 : .9,
  });
  group.append(shape);
  const polygon = (points: string, fill: string, outline = false) => svg("polygon", { points, fill, stroke: outline ? "var(--bg)" : "none" });
  if (swallow && orbit) {
    shape.append(
      polygon("9,0 -6,-6.5 -3,0 -6,6.5", "#4c91dd", true),
      polygon("9,0 -6,-6.5 -3,0", "#84c9fa"),
      polygon("4,-.8 -3,-4 -1,-1.5", "#c4e9ff"),
      polygon("-9,-5 -8,-2 -5,-1 -8,0 -9,3 -10,0 -13,-1 -10,-2", "#eab15c"),
    );
  } else if (swallow) {
    shape.append(
      polygon("0,-31 -10,-3 0,-9 10,-3", "#4c91dd", true),
      polygon("0,-31 -10,-3 0,-9", "#84c9fa"),
      polygon("-1,-25 -6,-7 -2,-10", "#c4e9ff"),
      svg("circle", { r: 2.5, fill: "#eab15c" }),
    );
  } else if (orbit) {
    shape.append(
      polygon("0,1 -6,-9 -4,-14 4,-14 6,-9", "#39aa97", true),
      polygon("0,1 -6,-9 -4,-14 0,-14", "#8fdcca"),
      svg("line", { x1: 0, x2: 0, y1: -6.5, y2: 0, stroke: "#125c55" }),
      svg("circle", { cy: -7.5, r: 1.6, fill: "#125c55" }),
      svg("rect", { x: -4, y: -16, width: 8, height: 3, rx: 1, fill: "#f9dfa3" }),
    );
  } else {
    shape.append(
      polygon("0,-34 -7,-16 -4,-3 4,-3 7,-16", "#39aa97", true),
      polygon("0,-34 -7,-16 -4,-3 0,-3", "#8fdcca"),
      svg("line", { x1: 0, x2: 0, y1: -32, y2: -19, stroke: "#125c55" }),
      svg("circle", { cy: -17, r: 2, fill: "#125c55" }),
      svg("circle", { r: 2.5, fill: "#eab15c" }),
    );
  }
  return group;
}

function ring(radius: number, width: number, color: string, from = 0, amount = 100) {
  const length = 2 * Math.PI * radius;
  const circle = svg("circle", { cx: center, cy: center, r: radius, fill: "none", stroke: color, "stroke-width": width });
  if (amount < 100) {
    circle.setAttribute("stroke-dasharray", String(length * amount / 100) + " " + length);
    circle.setAttribute("transform", "rotate(" + (from * 3.6 - 90) + " " + center + " " + center + ")");
  }
  return circle;
}

function paletteDate(date: string) {
  const days = Math.trunc(Date.parse(date + "T00:00:00Z") / 86_400_000);
  const index = (days % colors.length + colors.length) % colors.length;
  return "var(--series-" + index + ", " + (colors[index] ?? colors[0]) + ")";
}

function balance(label: string, window: QuotaWindow, kind: "weekly" | "session", now: number) {
  const group = el("div", "quota-window " + kind);
  const heading = el("div", "quota-balance");
  const observed = observedPercent(window);
  const percent = observed == null ? "—" : (100 - observed).toLocaleString("zh-CN", { maximumFractionDigits: 1 }) + "%";
  heading.append(el("span", "", label), el("strong", "", percent));
  const deadline = el("div", "quota-deadline muted");
  if (window.resetsAtMs) {
    const minutes = Math.max(0, Math.ceil((window.resetsAtMs - now) / 60_000));
    const days = Math.floor(minutes / 1440);
    const hours = Math.floor(minutes / 60);
    const caption = !minutes ? "待确认" : days ? "余 " + days + " 天 " + hours % 24 + " 小时"
      : hours ? "余 " + hours + " 小时 " + minutes % 60 + " 分" : "余 " + minutes + " 分钟";
    deadline.append(el("span", "", (minutes ? "重置 " : "记录 ") + formatTime(window.resetsAtMs)),
      el("span", "quota-countdown" + (minutes ? "" : " expired"), caption));
  } else {
    deadline.textContent = "等待重置时间";
  }
  group.append(heading, deadline);
  return group;
}

export function quotaBody(quota: Quota, settings: Settings) {
  const body = el("div");
  const now = Date.now();
  const weekly = observedPercent(quota.weekly), session = observedPercent(quota.session);
  const zone = settings.statisticsTimeZone === "local" ? Intl.DateTimeFormat().resolvedOptions().timeZone : "UTC";
  const pacing = !quota.error && quota.updatedAtMs <= now && quota.weekly && weekly != null && (quota.weekly.resetsAtMs ?? 0) > now
    ? weeklyPacing(quota.weekly, quota.updatedAtMs, settings.usesWeekdayWeeklyPacing, settings.statisticsTimeZone ?? "utc")
    : undefined;
  if (quota.weekly || quota.session) {
    const chart = svg("svg", { class: "quota-dial", viewBox: "0 0 136 136", role: "img" });
    const rows = [...quota.weeklyDaySegments ?? []].sort((a, b) => a.date.localeCompare(b.date));
    let attributed = 0;
    const segments = rows.map(row => {
      const used = Math.max(0, Math.min(Number.isFinite(row.usedPercent) ? row.usedPercent : 0, (weekly ?? 0) - attributed));
      attributed += used;
      return { ...row, used, color: paletteDate(row.date) };
    });
    const undated = (weekly ?? 0) - attributed;
    if (weekly != null) {
      chart.append(ring(outer, 8.5, "var(--border)"));
      if (undated > 0) chart.append(ring(outer, 2.6, "var(--weekly)", 0, weekly));
      let start = undated;
      for (const entry of segments) {
        if (entry.used > 0) {
          // Leave a small separation between recorded day segments; the legend retains exact readings.
          const gap = Math.min(0.8, entry.used * .14);
          chart.append(ring(outer, 8.5, entry.color, start + gap / 2, entry.used - gap));
        }
        start += entry.used;
      }
    }
    if (session != null) {
      chart.append(ring(inner, 5.5, "var(--border)"));
      if (session > 0) chart.append(ring(inner, 5.5, "var(--quota-session)", 0, session));
    }
    if (pacing) chart.append(pointer(pacing.expected, settings));
    const description = [weekly == null ? "" : "外环 本周期已用 " + weekly.toFixed(1) + "%",
      undated > 0 ? "细线中有 " + undated.toFixed(1) + " 个百分点缺少分日记录" : "",
      session == null ? "" : "内环 当前窗口已用 " + session.toFixed(1) + "%"].filter(Boolean).join("。");
    chart.setAttribute("aria-label", description);
    chart.append(svg("title"));
    chart.lastChild!.textContent = description;
    const readouts = el("div", "quota-readouts");
    if (quota.weekly) readouts.append(balance("本周剩余", quota.weekly, "weekly", now));
    if (quota.session) readouts.append(balance(quota.session.windowMinutes === 300 ? "5 小时剩余" : "当前窗口剩余", quota.session, "session", now));
    if (pacing) {
      const comparison = quotaPaceComparison(pacing.delta);
      const pace = el("p", "quota-pacing muted");
      pace.append(document.createTextNode("基准已用 " + pacing.expected.toFixed(0) + "% · "),
        el("span", comparison.className, comparison.text));
      readouts.append(pace);
    }
    const layout = el("div", "quota-layout");
    if (weekly != null || session != null) layout.append(chart);
    else layout.classList.add("quota-no-chart");
    layout.append(readouts);
    body.append(layout);
    if (segments.length && weekly != null) {
      const legend = el("div", "quota-day-legend");
      const today = dateKey(now, zone);
      for (const entry of segments) {
        const chip = el("span", "quota-day" + (entry.date === today ? " current" : ""));
        const dot = el("i");
        dot.style.backgroundColor = entry.color;
        if (entry.used === 0) dot.style.opacity = ".38";
        chip.append(dot, document.createTextNode(entry.date.slice(5)));
        chip.title = entry.date + " · 记录增量 " + entry.used.toLocaleString("zh-CN", { maximumFractionDigits: 2 }) + " 个百分点";
        chip.setAttribute("aria-label", chip.title);
        legend.append(chip);
      }
      body.append(legend);
    }
  }
  const reset = quota.resetCredits;
  const available = reset?.availableCount ?? quota.availableResetCredits;
  if (available != null) {
    const resetSection = el("details", "quota-extra");
    resetSection.dataset.panelState = "quota-extra";
    const summary = el("summary", "quota-reset-summary");
    summary.dataset.focusId = "quota-extra";
    summary.append(el("span", "", "额外重置"), el("strong", "", available + " 次可用"));
    resetSection.append(summary);
    const details = el("div", "quota-extra-body muted");
    if (reset?.nextExpiresAtMs) details.append(el("p", "", "最早到期 " + formatTime(reset.nextExpiresAtMs)));
    for (const credit of reset?.credits ?? []) {
      const statuses: Record<string, string> = { available: "可用", active: "可用", used: "已使用", consumed: "已使用", expired: "已到期" };
      details.append(el("p", "", (statuses[credit.status.toLowerCase()] ?? "状态待确认") + (credit.expiresAtMs ? " · " + formatTime(credit.expiresAtMs) : "")));
    }
    if (!details.childElementCount) details.append(el("p", "", "服务目前只提供可用次数。"));
    resetSection.append(details);
    body.append(resetSection);
  }
  return body;
}
