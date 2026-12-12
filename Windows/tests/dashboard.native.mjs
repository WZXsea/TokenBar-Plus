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

  await connection.evaluate("document.querySelector('button[aria-label=设置]')?.click()");
  await until(() => connection.evaluate("!!document.querySelector('form [name=recentLimit]')"),
    "Settings did not open");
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
  await selectPlatform(connection, "codex");
  await checkSavedLayout(connection);
}
