import { el, svg } from "./dom";
import { formatFirstTokenTime, type Platform, type SpeedPoint, type SpeedReport, type SpeedScope } from "./model";
import { speedChartScale, speedIdleAfterMs, speedPath, speedSelection, speedSeriesColors, speedSteps, speedTone, speedValue } from "./speed";

const scopes = [["main", "主智能体"], ["subagents", "子智能体"], ["all", "全部"]] as const;
const width = 360, height = 76;
const plot = { left: 31, top: 8, right: width - 5, bottom: 56 };

function pill(label: string, action: () => void) {
  const control = el("button", "", label);
  control.type = "button";
  control.addEventListener("click", action);
  return control;
}

function metric(label: string, value: HTMLElement) {
  const item = el("div");
  item.append(el("span", "muted", label), value);
  return item;
}

function pointKey(point: SpeedPoint): string {
  return JSON.stringify([point.endedAtMs, point.model, point.isSubagent, point.tokensPerSecond, point.durationMs, point.outputTokens]);
}

function chartText(x: number, y: number, anchor: string, value: string) {
  const text = svg("text", { x, y, "text-anchor": anchor, "dominant-baseline": "middle" });
  text.textContent = value;
  return text;
}

export function createSpeedPanel() {
  const section = el("details", "card dash-section speed-section");
  section.open = true;
  const summary = el("summary", "dash-summary");
  const title = el("h2", "", "生成速度");
  summary.append(title, el("span", "muted small", "本机"));
  const body = el("div", "speed-body");
  const switcher = el("div", "segmented speed-scopes");
  switcher.setAttribute("role", "group");
  switcher.setAttribute("aria-label", "智能体范围");
  const rate = el("strong", "speed-number");
  const latestRow = el("div", "speed-latest");
  latestRow.append(rate, el("span", "muted small", "tok/s"), switcher);
  const metrics = el("div", "speed-metrics");
  const today = el("span", "speed-metric-value");
  const average = el("span", "speed-metric-value");
  const firstToken = el("span", "speed-metric-value");
  const averageMetric = metric("样本均速", average);
  metrics.append(metric("今日全体均速", today), averageMetric, metric("首 Token", firstToken));
  const filters = el("div", "speed-filters");
  filters.setAttribute("role", "group");
  filters.setAttribute("aria-label", "模型筛选");
  const readout = el("div", "speed-readout muted");
  const announcement = el("span", "sr-only");
  announcement.setAttribute("role", "status");
  const chart = svg("svg", { viewBox: "0 0 " + width + " " + height, preserveAspectRatio: "none", class: "speed-chart",
    role: "img", "aria-label": "速率趋势。用左右方向键查看样本，Home 和 End 跳至首尾。",
  });
  const geometry = svg("g");
  const marker = svg("g", { class: "speed-marker", visibility: "hidden" });
  const cursor = svg("line", { x1: 0, x2: 0, y1: plot.top, y2: plot.bottom });
  const cursorDot = svg("circle", { r: 3.6 });
  marker.append(cursor, cursorDot);
  chart.append(geometry, marker);
  body.append(latestRow, metrics, filters, chart, readout, announcement);
  section.append(summary, body);

  let platform: Platform | undefined;
  let scope: SpeedScope = "main";
  let model: string | null = null;
  let report: SpeedReport | undefined;
  let pointIndex = -1;
  let plotted: Array<{ point: SpeedPoint; x: number; y: number }> = [];
  let overflow = new Set<number>();
  let geometryKey = "";
  let modelKey = "";
  let colors = speedSeriesColors([]);
  let axisTime = new Intl.DateTimeFormat("zh-CN", { timeZone: "UTC", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
  let pointTime = new Intl.DateTimeFormat("zh-CN", { timeZone: "UTC", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" });
  let timeZone = "UTC";
  let idleTimer: ReturnType<typeof setTimeout> | undefined;

  const scopeControls = scopes.map(([value, label]) => {
    const control = pill(label, () => {
      if (scope === value) return;
      scope = value;
      model = null;
      pointIndex = -1;
      draw();
    });
    switcher.append(control);
    return control;
  });

  function inspect(index: number, announce = false) {
    pointIndex = index;
    const row = plotted[index];
    marker.setAttribute("visibility", row ? "visible" : "hidden");
    const visible = plotted.length;
    if (!row) {
      readout.textContent = !visible ? "等待有效速率样本" : overflow.size ? "↑ " + overflow.size + " 个样本超出绘图区" : visible + " 个样本";
      return;
    }
    const { point, x, y } = row;
    cursor.setAttribute("x1", String(x));
    cursor.setAttribute("x2", String(x));
    cursorDot.setAttribute("cx", String(x));
    cursorDot.setAttribute("cy", String(y));
    cursorDot.setAttribute("fill", colors.get(point.model) ?? "var(--accent)");
    const label = [overflow.has(index) ? "↑ " : "", point.isSubagent ? "子" : "主", " · ", point.model || "模型未记录",
      " · ", speedValue(point.tokensPerSecond, false), " tok/s · ", pointTime.format(point.endedAtMs)].join("");
    readout.textContent = label;
    if (announce) announcement.textContent = label;
  }

  chart.addEventListener("pointermove", event => {
    const bounds = chart.getBoundingClientRect();
    const x = (event.clientX - bounds.left) * width / bounds.width;
    const y = (event.clientY - bounds.top) * height / bounds.height;
    let nearest = -1, distance = Infinity;
    plotted.forEach((point, index) => {
      const square = (point.x - x) ** 2 + (point.y - y) ** 2;
      if (square < distance) { nearest = index; distance = square; }
    });
    if (pointIndex !== nearest) inspect(nearest);
  });
  chart.addEventListener("pointerleave", () => { if (document.activeElement !== chart) inspect(-1); });
  chart.addEventListener("focus", () => { if (plotted.length) inspect(pointIndex < 0 ? plotted.length - 1 : pointIndex, true); });
  chart.addEventListener("blur", () => inspect(-1));
  chart.addEventListener("keydown", event => {
    const last = plotted.length - 1;
    if (last < 0) return;
    let next: number;
    switch (event.key) {
      case "ArrowLeft": next = Math.max(0, pointIndex - 1); break;
      case "ArrowRight": next = Math.min(last, pointIndex + 1); break;
      case "Home": next = 0; break;
      case "End": next = last; break;
      default: return;
    }
    event.preventDefault();
    inspect(next, true);
  });

  function drawGeometry(points: SpeedPoint[]) {
    const selectedPoint = plotted[pointIndex]?.point;
    const priorKey = pointIndex >= 0 && selectedPoint ? pointKey(selectedPoint) : null;
    const scale = speedChartScale(points);
    overflow = scale.overflow;
    const start = points[0]?.endedAtMs;
    const end = points.at(-1)?.endedAtMs;
    const interval = start != null && end != null ? end - start : 0;
    plotted = points.map(point => ({
      point,
      x: plot.left + (interval > 0 ? (point.endedAtMs - start!) / interval : .5) * (plot.right - plot.left),
      y: plot.bottom - Math.min(1, point.tokensPerSecond / scale.maximum) * (plot.bottom - plot.top),
    }));
    geometry.replaceChildren();
    for (const tick of [0, .5, 1]) {
      const y = plot.bottom - tick * (plot.bottom - plot.top);
      geometry.append(svg("line", { x1: plot.left, x2: plot.right, y1: y, y2: y, class: tick ? "speed-gridline" : "speed-axis" }),
        chartText(plot.left - 5, y, "end", speedValue(scale.maximum * tick)));
    }
    geometry.append(svg("line", { x1: plot.left, x2: plot.left, y1: plot.top, y2: plot.bottom, class: "speed-axis" }),
      chartText(plot.left - 5, 68, "end", "tok/s"));
    if (start != null && end != null) {
      const startDate = pointTime.format(start), endDate = pointTime.format(end);
      const sameDay = startDate.split(" ")[0] === endDate.split(" ")[0];
      const time = (ms: number) => sameDay ? axisTime.format(ms) : pointTime.format(ms).replace(/:\d{2}$/, "");
      if (start === end) geometry.append(chartText((plot.left + plot.right) / 2, 68, "middle", time(start)));
      else geometry.append(chartText(plot.left, 68, "start", time(start)), chartText(plot.right, 68, "end", time(end)));
    }
    const groups = new Map<string, typeof plotted>();
    for (const row of plotted) {
      const group = groups.get(row.point.model) ?? [];
      group.push(row);
      groups.set(row.point.model, group);
    }
    for (const [name, group] of groups) {
      const color = colors.get(name) ?? "var(--accent)";
      const first = group[0], end = group[group.length - 1];
      if (group.length > 1) {
        const path = speedPath(group);
        geometry.append(svg("path", { d: path + " L" + end.x + " " + plot.bottom + " L" + first.x + " " + plot.bottom + " Z", fill: color, class: "speed-area" }),
          svg("path", { d: path, stroke: color, class: "speed-line" }),
          svg("path", { d: speedSteps(group), stroke: color, class: "speed-line speed-steps" }));
      }
      if (end.point.tokensPerSecond <= scale.maximum) geometry.append(svg("circle", { cx: end.x, cy: end.y, r: 2.2, fill: color }));
    }
    for (const index of overflow) {
      const { x, y, point } = plotted[index];
      geometry.append(svg("path", { d: "M" + x + " " + (y - 4) + " l3 5 h-6 z", fill: colors.get(point.model) ?? "var(--accent)" }));
    }
    if (points.length) chart.setAttribute("tabindex", "0");
    else chart.removeAttribute("tabindex");
    const restored = priorKey === null ? -1 : plotted.findIndex(row => pointKey(row.point) === priorKey);
    inspect(restored >= 0 ? restored : document.activeElement === chart ? plotted.length - 1 : -1);
  }

  function draw() {
    const selection = speedSelection(report, scope, model);
    model = selection.selectedModel;
    const models = JSON.stringify(selection.models);
    if (modelKey !== models) {
      colors = speedSeriesColors(selection.models);
      const old = new Map(Array.from(filters.querySelectorAll("button")).map(control => [control.dataset.model, control]));
      const all = old.get(undefined) ?? pill("全部模型", () => selectModel(null));
      const expected = [all, ...selection.models.map(name => {
        const control = old.get(name) ?? pill(name || "模型未记录", () => selectModel(name));
        const dot = control.querySelector("i") ?? el("i");
        if (dot.parentElement !== control) {
          control.dataset.model = name;
          control.prepend(dot);
        }
        dot.style.backgroundColor = colors.get(name) ?? "var(--accent)";
        return control;
      })];
      Array.from(filters.children).forEach(control => { if (!expected.includes(control as HTMLButtonElement)) control.remove(); });
      expected.forEach((control, index) => {
        if (filters.children[index] !== control) filters.insertBefore(control, filters.children[index] ?? null);
      });
      modelKey = models;
    }
    filters.hidden = selection.models.length === 0;
    for (const control of filters.querySelectorAll("button")) {
      control.setAttribute("aria-pressed", String((control.dataset.model ?? null) === model));
    }
    scopeControls.forEach((control, index) => control.setAttribute("aria-pressed", String(scopes[index][0] === scope)));
    const latest = selection.latest;
    rate.textContent = speedValue(latest?.tokensPerSecond);
    rate.title = latest ? speedValue(latest.tokensPerSecond, false) + " tok/s · " + pointTime.format(latest.endedAtMs) : "等待有效速率样本";
    const mainSample = report?.main.latest ?? null;
    clearTimeout(idleTimer);
    const now = Date.now();
    rate.dataset.tone = speedTone(latest, mainSample, now);
    if (mainSample && rate.dataset.tone !== "idle") {
      idleTimer = setTimeout(() => { rate.dataset.tone = "idle"; }, mainSample.endedAtMs + speedIdleAfterMs - now);
    }
    const metricRate = (value: number | null | undefined) => value == null ? "—" : speedValue(value) + " tok/s";
    today.textContent = metricRate(report?.todayTokensPerSecond);
    average.textContent = metricRate(selection.average);
    firstToken.textContent = formatFirstTokenTime(latest?.timeToFirstTokenMs);
    const next = timeZone + models + JSON.stringify(selection.points);
    if (next !== geometryKey) {
      drawGeometry(selection.points);
      geometryKey = next;
    }
  }

  function selectModel(next: string | null) {
    model = next;
    pointIndex = -1;
    draw();
  }

  return {
    section,
    update(nextPlatform: Platform, nextReport: SpeedReport | undefined, zone: string) {
      if (platform !== nextPlatform) {
        platform = nextPlatform;
        scope = "main";
        model = null;
        pointIndex = -1;
        geometryKey = "";
        title.textContent = platform === "zcode" ? "响应速率" : "生成速度";
      }
      if (timeZone !== zone) {
        timeZone = zone;
        const clock = { timeZone: zone, hour: "2-digit", minute: "2-digit", hourCycle: "h23" } as const;
        axisTime = new Intl.DateTimeFormat("zh-CN", clock);
        pointTime = new Intl.DateTimeFormat("zh-CN", { ...clock, month: "2-digit", day: "2-digit", second: "2-digit" });
      }
      report = nextReport;
      draw();
    },
  };
}
