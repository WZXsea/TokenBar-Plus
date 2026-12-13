// Exercises the real panel and the shared Helper with synthetic local Codex transcripts.
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { evidence, root, settingsDirectories, until } from "./native-harness.mjs";

const platforms = ["codex", "claude", "grok", "antigravity", "zcode", "workbuddy"];
const legacySections = ["speed", "credits", "quota", "today", "weekly", "history", "recent", "memory"];
const savedSections = ["credits", "today", "quota", "weekly", "history", "recent", "memory"];
const preview = "Synthetic TokenBar verification prompt";
const workDirectory = () => path.join(root, "合成用量", "中文工作区");
const dataRoot = platform => path.join(root, "合成用量", platform === "codex" ? "Codex 本地记录" : platform);
const tokenTotal = tokens => Object.values(tokens).reduce((sum, value) => sum + value, 0);

function writeTranscript(endedAt, input, output) {
  const sessionId = randomUUID();
  const iso = value => new Date(value).toISOString();
  const entry = (value, type, payload) => ({ timestamp: iso(value), type, payload });
  const usage = { input_tokens: input, output_tokens: output, cached_input_tokens: 20, reasoning_output_tokens: 10 };
  const content = [
    entry(endedAt - 1100, "session_meta", { id: sessionId, model_provider: "openai", cwd: workDirectory() }),
    entry(endedAt - 1000, "turn_context", { model: "gpt-5.4-mini", effort: "high" }),
    entry(endedAt - 1000, "event_msg", { type: "user_message", message: preview }),
    entry(endedAt - 100, "response_item", { type: "message", role: "assistant", channel: "final",
      content: [{ type: "output_text", text: "Synthetic TokenBar verification answer" }] }),
    entry(endedAt, "event_msg", { type: "token_count", info: { total_token_usage: usage, last_token_usage: usage } }),
  ];
  const directory = path.join(dataRoot("codex"), "sessions", ...iso(endedAt).slice(0, 10).split("-"));
  mkdirSync(directory, { recursive: true });
  writeFileSync(path.join(directory, "rollout-" + iso(endedAt).slice(0, 19).replaceAll(":", "-") + "-" + sessionId + ".jsonl"),
    content.map(row => JSON.stringify(row)).join("\n") + "\n", "utf8");
}

export async function seedDashboard() {
  mkdirSync(workDirectory(), { recursive: true });
  for (const platform of platforms) mkdirSync(dataRoot(platform), { recursive: true });
  const legacy = {
    refreshSeconds: 300, recentLimit: 17, theme: "system", taskbarEnabled: false,
    taskbarPlatform: "all", taskbarPosition: "right", checkForUpdates: false,
    showClaude: true, showGrok: true, showAntigravity: true,
    syncEnabled: false, memoryEnabled: false, autostart: false,
  };
  for (const platform of platforms) {
    if (platform !== "zcode" && platform !== "workbuddy") legacy[platform + "Home"] = dataRoot(platform);
  }
  const bytes = JSON.stringify(legacy, null, 2) + "\n";
  for (const directory of settingsDirectories()) {
    mkdirSync(directory, { recursive: true });
    writeFileSync(path.join(directory, "settings.json"), bytes, "utf8");
  }
  const sinceMidnight = Date.now() % 86_400_000;
  if (sinceMidnight < 2500) await delay(2500 - sinceMidnight);
  writeTranscript(Date.now() - 300, 120, 40);
  return bytes;
}

export const fixtureRoots = () => Object.fromEntries(platforms.map(platform => [platform, dataRoot(platform)]));
export const appendSyntheticActivity = () => writeTranscript(Date.now() - 300, 160, 60);

export async function selectPlatform(connection, platform) {
  await connection.evaluate("document.querySelector('.provider-tabs [data-focus-id=" + JSON.stringify(platform) + "]')?.click()");
  await until(async () => {
    const selected = await connection.evaluate("document.querySelector('.provider-tabs [aria-pressed=true]')?.dataset.focusId");
    return selected === platform && await connection.invoke("get_active_platform") === platform;
  }, "Platform selection did not reach the native panel: " + platform);
}

async function checkDashboardData(connection, expectedTotal) {
  return until(async () => {
    const dashboard = await connection.invoke("get_dashboard");
    const source = dashboard.snapshot?.sources?.find(source => source.platform === "codex");
    const main = dashboard.speeds?.codex?.main;
    const total = source && tokenTotal(source.today.tokens);
    if (total !== expectedTotal || !main?.latest || dashboard.refreshing) return false;
    assert.equal(main.latest.model, "gpt-5.4-mini");
    assert(main.latest.tokensPerSecond > 0);
    assert(dashboard.snapshot.sessions.some(session => session.platform === "codex" && session.requests.some(
      request => request.promptPreview === preview)), "The helper did not parse the synthetic transcript");
    return dashboard;
  }, "The shared Helper did not publish the expected synthetic token total: " + expectedTotal);
}

function checkSavedLayout(connection) {
  return until(async () => {
    const order = await connection.evaluate(
      "Array.from(document.querySelectorAll('main [data-panel]')).map(el => el.dataset.panel)");
    return order.includes("today") && order.includes("quota") && order.indexOf("today") < order.indexOf("quota") &&
      !order.includes("speed");
  }, "Rendered dashboard did not preserve customized section order and visibility");
}

async function verifyAppearance(connection, legacySettings, capture, report) {
  const skin = () => connection.evaluate("document.documentElement.dataset.skin");
  const choose = id => connection.evaluate("document.querySelector('[data-choose-skin=" + JSON.stringify(id) + "]').click()");
  const field = (name, value) => connection.evaluate(`(() => {
    const control = document.querySelector('form').elements.namedItem(${JSON.stringify(name)});
    if (typeof ${JSON.stringify(value)} === 'boolean') control.checked = ${JSON.stringify(value)};
    else control.value = ${JSON.stringify(value)};
    control.dispatchEvent(new Event('change', { bubbles: true }));
  })()`);
  assert.equal(await skin(), "glass");
  assert.equal((await connection.invoke("get_appearance")).skin, "glass");
  assert.equal(await connection.evaluate("document.querySelectorAll('.skin-gallery [data-choose-skin]').length"), 11);
  await connection.evaluate("document.querySelector('#settings-appearance').open = true");
  await field("recentLimit", "5");

  const variants = ["graphite", "midnight", "paper", "amber", "vfd", "swiss", "cyber", "celadon", "pop", "abyss", "glass"];
  for (const id of variants) {
    await choose(id);
    assert.equal(await skin(), id);
    assert.equal(await connection.evaluate("document.querySelector('[aria-pressed=true][data-choose-skin]').dataset.chooseSkin"), id);
    await connection.evaluate("document.querySelector('.settings .back').click()");
    await until(() => connection.evaluate("!!document.querySelector('[data-panel=today]') && !document.querySelector('#app').getAnimations().length"),
      "The themed dashboard did not settle");
    assert.equal(await connection.evaluate("document.querySelector('.speed-filters [data-model][aria-pressed=true]')?.dataset.model"),
      "gpt-5.4-mini");
    assert.equal(await connection.evaluate("document.querySelector('.history-range [aria-pressed=true]')?.textContent"), "近 30 天");
    if (["paper", "celadon"].includes(id)) {
      assert.equal(await connection.evaluate("getComputedStyle(document.querySelector('.provider-tabs .selected')).backgroundColor"),
        "rgba(0, 0, 0, 0)");
    }
    if (id === "amber") {
      assert.deepEqual(await connection.evaluate(`[
        getComputedStyle(document.documentElement).backgroundImage,
        getComputedStyle(document.querySelector('#app')).backgroundImage,
        getComputedStyle(document.querySelector('.titlebar'), '::before').width,
        getComputedStyle(document.querySelector('.dash-summary h2'), '::before').height,
      ]`), ["none", "none", "4px", "10px"]);
    }
    await capture("synthetic-" + id + "-dashboard");
    await connection.evaluate("document.querySelector('button[aria-label=设置]').click()");
    await until(() => connection.evaluate("!!document.querySelector('form [name=recentLimit]')"),
      "Settings did not reopen");
  }
  assert.equal(await connection.evaluate("document.querySelector('[name=recentLimit]').value"), "5");
  await choose("cyber");
  await connection.rpc("Emulation.setDeviceMetricsOverride", { width: 384, height: 740, deviceScaleFactor: 1, mobile: false });
  try {
    await until(() => connection.evaluate("document.querySelectorAll('.settings-group:not([hidden])').length === 9"),
      "The narrow viewport did not restore all settings groups");
    assert.equal(await connection.evaluate("getComputedStyle(document.querySelector('.skin-gallery')).gridTemplateColumns.split(' ').length"), 2);
  } finally {
    await connection.rpc("Emulation.clearDeviceMetricsOverride", {});
  }
  await field("textureEnabled", false);
  assert.equal(await connection.evaluate("document.documentElement.dataset.texture"), "none");
  await field("compact", true);
  assert.equal(await connection.evaluate("document.documentElement.dataset.compact"), "true");

  await connection.rpc("Emulation.setDeviceMetricsOverride", { width: 760, height: 740, deviceScaleFactor: 1, mobile: false });
  try {
    await until(() => connection.evaluate("matchMedia('(min-width: 620px)').matches && document.querySelectorAll('.settings-group:not([hidden])').length === 1"),
      "The wider WebView2 viewport did not enable settings navigation");
    assert.equal(await connection.evaluate("document.querySelector('[aria-current=true]').textContent"), "外观");
    assert.equal(await connection.evaluate("getComputedStyle(document.querySelector('.settings-sidebar nav')).display"), "grid");
    await capture("synthetic-appearance-settings");
    await connection.evaluate(`(() => {
      const search = document.querySelector('.settings-search');
      search.value = '最近会话数量';
      search.dispatchEvent(new Event('input', { bubbles: true }));
    })()`);
    assert.equal(await connection.evaluate("document.querySelector('.settings-group:not([hidden])').id"), "settings-display");
    assert.equal(await connection.evaluate("document.querySelector('[name=recentLimit]').value"), "5");
    await connection.evaluate(`(() => {
      const search = document.querySelector('.settings-search');
      search.value = '';
      search.dispatchEvent(new Event('input', { bubbles: true }));
    })()`);
    await connection.rpc("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: "light" }] });
    await field("followsSystem", true);
    await field("lightSkin", "celadon");
    await field("darkSkin", "midnight");
    await until(async () => await skin() === "celadon", "Light mode did not select its configured skin");
    await connection.rpc("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: "dark" }] });
    await until(async () => await skin() === "midnight", "Dark mode did not select its configured skin");
    await connection.evaluate("document.querySelector('[data-reset-appearance]').click()");
    assert.equal(await skin(), "graphite");
    assert.equal(await connection.evaluate("document.querySelector('[name=recentLimit]').value"), "5");
    assert.equal(await connection.evaluate("document.documentElement.dataset.compact"), "false");
    assert.equal(await connection.evaluate("document.documentElement.dataset.texture"), "grain");
    await field("recentLimit", String(legacySettings.recentLimit));
  } finally {
    await connection.rpc("Emulation.setEmulatedMedia", { features: [] });
    await connection.rpc("Emulation.clearDeviceMetricsOverride", {});
  }
  await choose("abyss");
  await until(async () => (await connection.invoke("get_appearance")).skin === "abyss", "The selected skin was not persisted");
  assert.deepEqual((await connection.invoke("get_dashboard")).settings, legacySettings);
  report.push({ check: "11 skins, appearance-only persistence, settings search and draft", outcome: "passed" });
}

async function verifySettingsGeometry(connection, report) {
  const geometry = async () => (await connection.invoke("test_lifecycle_status")).geometry;
  const viewport = () => connection.evaluate("innerWidth");
  const visible = () => connection.invoke("plugin:window|is_visible", { label: "main" });
  const panels = () => connection.evaluate("Array.from(document.querySelectorAll('main.dashboard [data-panel]')).map(item => item.dataset.panel)");
  const before = await panels();
  const storedSkin = await connection.evaluate("document.documentElement.dataset.skin");
  await connection.invoke("test_lifecycle_action", { action: "customize-panel" });
  const original = await geometry();
  assert(original, "Native geometry is unavailable");
  const { bounds, work, scale } = original;
  const width = bounds.right - bounds.left;
  const frame = width - original.clientWidth;
  const expected = Math.min(work.right - work.left, Math.max(width, Math.round(820 * scale) + frame));
  const isRestored = async () => {
    const state = await geometry();
    return state && Object.entries(bounds).every(([key, value]) => value === state.bounds[key]);
  };
  const checkExpanded = async () => {
    await until(() => connection.evaluate("!!document.querySelector('.settings form')"), "Settings did not load");
    const current = await until(async () => {
      const actual = await geometry();
      return actual && Math.abs(actual.bounds.right - actual.bounds.left - expected) <= 1 && actual;
    }, "The native panel did not temporarily expand to the work-area width");
    assert(current.bounds.left >= work.left && current.bounds.top >= work.top &&
      current.bounds.right <= work.right && current.bounds.bottom <= work.bottom);
    const wide = (expected - frame) / scale >= 620;
    await until(async () => (await viewport() >= 620) === wide &&
      await connection.evaluate("getComputedStyle(document.querySelector('.settings-sidebar nav')).display") === (wide ? "grid" : "none"),
    "The settings navigation did not respond to the actual panel width");
  };

  await connection.evaluate("document.querySelector('button[aria-label=设置]').click()");
  await checkExpanded();
  await connection.evaluate("document.querySelector('.settings .back').click()");
  await until(isRestored, "Returning from settings did not restore the customized native geometry");
  await connection.evaluate(`{
    const settings = () => window.dispatchEvent(new KeyboardEvent('keydown', { key: ',', ctrlKey: true }));
    settings();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    settings();
  }`);
  await checkExpanded();
  await connection.evaluate("window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))");
  await until(isRestored, "Returning from a rapid shortcut sequence did not restore the geometry");

  await connection.invoke("test_lifecycle_action", { action: "open-settings" });
  await checkExpanded();
  await connection.evaluate("document.querySelector('button[aria-label=收起到托盘]').click()");
  await until(async () => !await visible() && await isRestored(), "Hiding open settings did not restore native geometry");
  await connection.invoke("test_lifecycle_action", { action: "open-panel" });
  await until(async () => await visible() && (await panels()).length > 0, "The restored panel did not reopen the dashboard");
  assert.deepEqual(await panels(), before);
  assert.equal(await connection.evaluate("document.documentElement.dataset.skin"), storedSkin);
  assert.equal(await connection.invoke("get_active_platform"), "codex");
  report.push({ check: "native settings window geometry and restoration", outcome: "passed", original, expandedWidth: expected });
}

async function panelSurface(connection) {
  const surface = await connection.evaluate(`(() => {
    const app = document.querySelector('#app');
    const background = node => {
      const { backgroundColor, backgroundImage } = getComputedStyle(node);
      return [backgroundColor, backgroundImage];
    };
    const { top, width, height } = app.getBoundingClientRect();
    return {
      page: [document.documentElement, document.body].map(background),
      panelColor: background(app)[0], opacity: Number(getComputedStyle(app).opacity),
      widthScale: width / app.offsetWidth, heightScale: height / app.offsetHeight,
      top, emptyCorner: !app.contains(document.elementFromPoint(2, 2)),
    };
  })()`);
  const transparent = ["rgba(0, 0, 0, 0)", "none"];
  assert.deepEqual(surface.page, [transparent, transparent]);
  assert.match(surface.panelColor, /^rgb\(/, "The panel skin must supply an opaque background");
  return surface;
}

async function verifyRestingPanelSurface(connection) {
  await until(() => connection.evaluate("document.querySelector('#app').dataset.panelOpen === 'true' && !document.querySelector('#app').getAnimations().length"),
    "The panel did not settle to its visible surface");
  assert.equal(await connection.rpc("TokenBar.getWebViewBackgroundAlpha", {}), 0, "WebView2's native background is opaque");
  const { opacity, widthScale, heightScale, top } = await panelSurface(connection);
  assert.equal(opacity, 1);
  assert.equal(top, 0);
  assert(Math.abs(widthScale - 1) < 0.01 && Math.abs(heightScale - 1) < 0.01);
}

async function verifyPanelMotion(connection, report, capture) {
  const visible = () => connection.invoke("plugin:window|is_visible", { label: "main" });
  await verifyRestingPanelSurface(connection);
  await connection.evaluate(`{
    const app = document.querySelector('#app');
    const animate = app.animate;
    window.syntheticPanelAnimations = [];
    app.animate = function (frames, options) {
      const result = animate.call(this, frames, options);
      const { duration } = result.effect.getTiming();
      const keyframes = result.effect.getKeyframes();
      syntheticPanelAnimations.push({ duration, keyframes });
      if (duration === 205 && window.syntheticFreezeEntry) {
        result.pause();
        result.currentTime = 40;
      }
      return result;
    };
  }`);
  const motion = value => connection.rpc("Emulation.setEmulatedMedia", {
    features: [{ name: "prefers-reduced-motion", value }],
  });
  const animations = () => connection.evaluate("syntheticPanelAnimations");
  async function cycle(checkTransition = false) {
    await connection.evaluate("document.querySelector('button[aria-label=收起到托盘]').click()");
    await until(async () => !await visible(), "The panel close control did not hide the native window");
    await connection.invoke("test_lifecycle_action", { action: "open-panel" });
    if (checkTransition) {
      await until(() => connection.evaluate("document.querySelector('#app').getAnimations().some(animation => animation.playState === 'paused')"),
        "WebView2 did not show the anchored popup frame");
      const { opacity, widthScale, heightScale, top, emptyCorner } = await panelSurface(connection);
      assert(widthScale > 0.38 && widthScale < 1 && Math.abs(widthScale - heightScale) < 0.01);
      assert(opacity > 0.3 && opacity < 1 && top > 0 && emptyCorner);
      await capture("synthetic-popup-opening");
      await connection.evaluate("document.querySelector('#app').getAnimations().forEach(animation => animation.play())");
    }
    await until(() => connection.evaluate("document.querySelector('#app').dataset.panelOpen === 'true' && !document.querySelector('#app').getAnimations().length"),
      "The native window did not finish its popup animation");
  }
  try {
    await motion("no-preference");
    await connection.evaluate("window.syntheticFreezeEntry = true");
    await cycle(true);
    await connection.evaluate("delete window.syntheticFreezeEntry");
    const animated = await animations();
    assert.deepEqual(animated.map(animation => animation.duration), [120, 205]);
    assert.deepEqual(animated[1].keyframes.map(frame => frame.transform), ["scale(0.38)", "scale(1)"]);
    assert.deepEqual(animated[1].keyframes.map(frame => frame.opacity), ["0.3", "1"]);
    assert.deepEqual(animated[1].keyframes.map(frame => frame.transformOrigin), ["50% 100%", "50% 100%"]);
    await connection.invoke("test_lifecycle_action", { action: "open-panel" });
    await selectPlatform(connection, "claude");
    await selectPlatform(connection, "codex");
    assert.deepEqual(await animations(), animated, "Reopening an already visible panel or switching platforms replayed the popup");
    await motion("reduce");
    await cycle();
    assert.deepEqual(await animations(), animated);
    await verifyRestingPanelSurface(connection);
  } finally {
    await connection.evaluate("delete document.querySelector('#app').animate; delete window.syntheticPanelAnimations; delete window.syntheticFreezeEntry");
    await connection.rpc("Emulation.setEmulatedMedia", { features: [] });
  }
  report.push({ check: "transparent WebView2 background, anchored popup, platform switches and reduced motion", outcome: "passed" });
}

export async function verifyDashboard(connection, legacyBytes, report) {
  async function capture(name) {
    try {
      const image = await connection.rpc("Page.captureScreenshot", { format: "png", captureBeyondViewport: false });
      assert(image.data);
      writeFileSync(path.join(evidence, name + ".png"), Buffer.from(image.data, "base64"));
      report.push({ check: name, outcome: "passed" });
    } catch (error) {
      report.push({ check: name, outcome: "unavailable", reason: error.message });
    }
  }
  const initial = await checkDashboardData(connection, 160);
  await until(async () => {
    const quota = (await connection.invoke("get_dashboard")).quotas?.codex;
    return quota?.weekly?.usedPercent === 48 && quota.session?.usedPercent === 22 && quota.planType === "pro";
  }, "The isolated quota response did not reach the two configured windows");
  report.push({ check: "offline Codex quota windows", outcome: "passed", weeklyRemaining: 52, sessionRemaining: 78 });
  assert.equal(initial.settings.recentLimit, 17);
  assert.equal(initial.settings.refreshSeconds, 300);
  assert.equal(initial.settings.taskbarTop, "todayTokens");
  assert.equal(initial.settings.taskbarBottom, "weeklyRemaining");
  assert.deepEqual(initial.settings.sections, legacySections);
  assert.equal(initial.settings.syncEnabled, false);
  assert.equal(initial.settings.checkForUpdates, false);
  assert.equal(initial.settings.codexHome, dataRoot("codex"));
  const data = await connection.invoke("test_lifecycle_status");
  assert.equal(data.panelExists, true);
  const expectedRate = initial.speeds.codex.main.latest.tokensPerSecond;
  await until(async () => {
    const rate = await connection.evaluate("document.querySelector('[data-panel=speed] .speed-number')?.textContent");
    return Math.abs(Number(rate) - expectedRate) < .01;
  },
    "The default speed panel did not render the synthetic observation");
  await capture("synthetic-default");

  // Exercise the real WebView2 binary IPC channel, including two taps and world release.
  const sand = await connection.evaluate(`(async () => {
    const sessionId = crypto.randomUUID();
    const request = (action, elapsedMs = 0) => window.__TAURI_INTERNALS__.invoke('sand_frame',
      { request: { sessionId, action, upperCount: 4312, lowerCount: 1078, elapsedMs } });
    const initial = new DataView(await request('still'));
    const first = new DataView(await request('tap'));
    await request('step', 42);
    const second = new DataView(await request('tap'));
    const moved = new DataView(await request('step', 42));
    let changed = 0;
    for (let offset = 4; offset < moved.byteLength; offset += 16) {
      if (moved.getFloat32(offset, true) !== initial.getFloat32(offset, true)
          || moved.getFloat32(offset + 4, true) !== initial.getFloat32(offset + 4, true)) changed++;
    }
    await request('close');
    let retired = false;
    try { await request('step', 40); } catch { retired = true; }
    return { version:initial.getUint8(0), count:initial.getUint16(2,true), bytes:initial.byteLength,
      active:[first.getUint8(1),second.getUint8(1)], changed, retired };
  })()`);
  assert.equal(sand.version, 1);
  assert.equal(sand.count, 5390);
  assert.equal(sand.bytes, 4 + 5390 * 16);
  assert.deepEqual(sand.active, [1, 1]);
  assert(sand.changed > 0 && sand.retired);
  report.push({ check: "WebView2 Box2D round trip", outcome: "passed", ...sand });
  console.log("PASS [hourglass] 5390 real grains, two taps and retired-session rejection.");

  await connection.evaluate(`{
    document.querySelector('.speed-filters [data-model="gpt-5.4-mini"]').click();
    Array.from(document.querySelectorAll('.history-range button')).find(button => button.textContent === '近 30 天').click();
  }`);
  await connection.evaluate("document.querySelector('button[aria-label=设置]')?.click()");
  await until(() => connection.evaluate("!!document.querySelector('form [name=recentLimit]')"),
    "Settings did not open");
  await verifyAppearance(connection, initial.settings, capture, report);
  const roots = fixtureRoots();
  const fields = {
    theme: "dark", accentColor: "#3769a3", quotaPointer: "nib", quotaPointerPosition: "center",
    quotaLineStyle: "thick", taskbarTop: "speed", taskbarBottom: "hidden",
    taskbarPosition: "left", refreshSeconds: "300", recentLimit: "17",
    zcodeHome: roots.zcode, workbuddyHome: roots.workbuddy,
  };
  await connection.evaluate(`
    (() => {
      const values = ${JSON.stringify(fields)};
      const form = document.querySelector("form");
      for (const [key, value] of Object.entries(values)) {
        const control = form.elements.namedItem(key);
        if (!control) throw Error("Missing settings control: " + key);
        control.value = value;
        control.dispatchEvent(new Event("change", { bubbles: true }));
      }
      for (const key of ["showZcode", "showWorkbuddy", "taskbarSparkline", "taskbarRotateModels"]) {
        const control = form.elements.namedItem(key);
        control.checked = key.startsWith("show");
        control.dispatchEvent(new Event("change", { bubbles: true }));
      }
      const rows = Array.from(form.querySelectorAll(".section-editor li"));
      rows[0].querySelector("input").click();
      rows[3].querySelector(".move-up").click();
      form.requestSubmit();
    })()`);
  const saved = await until(async () => {
    const dashboard = await connection.invoke("get_dashboard");
    return dashboard.settings.showZcode && dashboard.settings.showWorkbuddy && dashboard.settings;
  }, "The settings form did not save the six-platform configuration");
  assert.deepEqual(saved.sections, savedSections);
  assert.equal(saved.taskbarTop, "speed");
  assert.equal(saved.taskbarBottom, "hidden");
  assert.equal(saved.workbuddyHome, roots.workbuddy);
  assert.equal(saved.quotaPointer, "nib");
  assert.equal(saved.quotaLineStyle, "thick");
  assert.equal(saved.theme, "dark");
  assert.equal(saved.recentLimit, 17);
  const backups = settingsDirectories().map(directory => path.join(directory, "settings.pre-parity.json")).filter(existsSync);
  assert(backups.length > 0, "The original settings bytes were not backed up");
  assert(backups.some(file => readFileSync(file, "utf8") === legacyBytes), "The rollback copy does not match the legacy input bytes");

  for (const platform of platforms) await selectPlatform(connection, platform);
  await selectPlatform(connection, "codex");
  await checkDashboardData(connection, 160);
  await checkSavedLayout(connection);
  const year = await connection.invoke("get_year_history");
  assert.equal(year.days.length, 366);
  assert.equal(year.sessions.length, 0);
  assert.equal(year.timezone, "UTC");
  assert.equal(tokenTotal(year.sources.find(s => s.platform === "codex").today.tokens), 160);
  assert.equal(tokenTotal((await connection.invoke("get_dashboard")).snapshot.today.tokens), 160);
  report.push({ check: "isolated annual query", outcome: "passed", days: year.days.length });
  appendSyntheticActivity();
  await until(() => connection.evaluate("!!document.querySelector('button.refresh:not([disabled])')"),
    "Refresh control did not enable");
  await connection.evaluate("document.querySelector('button.refresh')?.click()");
  await checkDashboardData(connection, 380);
  await until(() => connection.evaluate("document.querySelector('[data-panel=today]')?.textContent?.includes('380')"),
    "The today usage panel did not reflect refreshed totals");
  report.push({ check: "dashboard", outcome: "passed", platforms, refreshedTokens: 380 });
  console.log("PASS [dashboard] Six platform tabs, settings form, layout, Chinese paths, and live synthetic refresh.");

  await capture("synthetic-dashboard");
  await verifySettingsGeometry(connection, report);
  await verifyPanelMotion(connection, report, capture);
}

export async function verifyRelaunch(connection) {
  const refreshed = await checkDashboardData(connection, 380);
  const settings = refreshed.settings;
  assert.deepEqual(settings.sections, savedSections);
  assert.equal(settings.recentLimit, 17);
  assert.equal(settings.taskbarTop, "speed");
  assert.equal(settings.taskbarBottom, "hidden");
  assert.equal(settings.theme, "dark");
  assert.equal(settings.quotaPointer, "nib");
  assert.equal(settings.zcodeHome, dataRoot("zcode"));
  assert.equal((await connection.invoke("get_appearance")).skin, "abyss");
  await until(() => connection.evaluate("document.documentElement.dataset.skin === 'abyss'"),
    "The saved skin did not return after recreating the WebView");
  await selectPlatform(connection, "codex");
  await checkSavedLayout(connection);
  await verifyRestingPanelSurface(connection);
}
