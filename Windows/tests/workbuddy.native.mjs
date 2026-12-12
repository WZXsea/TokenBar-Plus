import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { evidence, until } from "./native-harness.mjs";
import { selectPlatform } from "./dashboard.native.mjs";

export async function measurePanel(connection, count, platform, report) {
  const samples = [];
  const state = () => connection.invoke("test_lifecycle_status");
  const shown = () => connection.invoke("plugin:window|is_visible", { label: "main" });
  const first = await state();
  for (let i = 0; i < count; i++) {
    await connection.invoke("test_lifecycle_action", { action: "close-panel" });
    await until(async () => !await shown(), "A repeated close failed to hide the panel");
    const start = performance.now();
    await connection.invoke("test_lifecycle_action", { action: "open-panel" });
    await connection.evaluate("new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))");
    samples.push(performance.now() - start);
    assert.equal(await shown(), true);
    if (platform === "workbuddy") {
      await until(async () => (await state()).sand.still >= first.sand.still + i + 1,
        "The reopened WorkBuddy panel did not resume from a new static frame");
    }
  }
  samples.sort((a, b) => a - b);
  const percentile = q => Math.round(samples[Math.ceil(samples.length * q) - 1]);
  const last = await state();
  assert.equal(last.pid, first.pid);
  assert.equal(last.sand.flow, first.sand.flow, "Repeated opens replayed a historical charge");
  report.push({ check: "warm open through second animation frame", outcome: "passed",
    build: "ui-test", platform, count, medianMs: percentile(.5), p95Ms: percentile(.95), maxMs: percentile(1) });
}

export async function verifyWorkBuddy(connection, report) {
  const stats = async () => (await connection.invoke("test_lifecycle_status")).sand;
  const observe = phase => connection.invoke("test_portal_sample", { phase });
  const credits = async () => (await connection.invoke("get_dashboard")).credits;
  const click = selector => connection.evaluate("document.querySelector(" + JSON.stringify(selector) + ").click()");
  const mode = value => connection.rpc("Emulation.setEmulatedMedia", {
    features: value ? [{ name: "prefers-reduced-motion", value }] : [],
  });
  const capture = async file => {
    try {
      const image = await connection.rpc("Page.captureScreenshot", { format: "png", captureBeyondViewport: false });
      writeFileSync(path.join(evidence, file), Buffer.from(image.data, "base64"));
    } catch (error) {
      report.push({ check: file, outcome: "unavailable", reason: error.message });
    }
  };
  // Keep both samples on the same calendar day on a UTC-configured runner.
  const remaining = 86_400_000 - Date.now() % 86_400_000;
  if (remaining < 15_000) await delay(remaining + 100);
  const baseline = await stats();
  await mode("no-preference");
  await selectPlatform(connection, "workbuddy");
  await observe("initial");
  const first = await credits();
  assert.equal(first.remaining, 850);
  assert.equal(first.days.length, 7);
  assert.equal(first.days.at(-1).amount, 150);
  assert.equal(first.days.at(-1).coverage, "complete");
  assert(first.days.slice(0, 6).every(day => Object.is(day.amount, 0)), "Covered empty days must show unsigned zero");
  assert.equal(first.groups.reduce((sum, group) => sum + group.remaining, 0), 850);
  await connection.evaluate("document.querySelector('[data-panel=credits]').open = true");
  await connection.evaluate("document.querySelector('.wb-hourglass').scrollIntoView({ block:'center' })");
  await until(async () => (await stats()).still > baseline.still, "The active credits panel did not request its first native frame");
  await delay(1100);
  await capture("synthetic-workbuddy.png");
  await click(".wb-hourglass");
  await delay(100);
  await click(".wb-hourglass");
  await until(async () => (await stats()).tap >= baseline.tap + 2, "The two hourglass taps were not delivered");
  await click(".wb-face");
  await until(() => connection.evaluate("!document.querySelector('.wb-composition').hidden"),
    "Balance did not switch to credit sources");
  await delay(650);
  await capture("synthetic-sources.png");
  await click(".wb-face");
  await until(() => connection.evaluate("!document.querySelector('.wb-total').hidden"), "Balance did not return");

  await observe("balance");
  await delay(2700);
  assert.equal((await stats()).flow, baseline.flow, "A balance drop without a matching charge moved sand");
  assert.equal((await credits()).days.at(-1).amount, 150);
  await observe("confirmed");
  const confirmed = await credits();
  assert.equal(confirmed.remaining, 750);
  assert.equal(confirmed.days.at(-1).amount, 250);
  await until(async () => (await stats()).flow === baseline.flow + 1, "Delayed matching ledger did not release the gate");
  await observe("confirmed");
  await delay(200);
  const flowing = await stats();
  assert.equal(flowing.flow, baseline.flow + 1, "A repeated ledger opened the gate twice");
  assert(flowing.step > baseline.step, "No physical steps were processed on the visible panel");
  report.push({ check: "WebView2 portal fixtures, late charge and two taps", outcome: "passed",
    synthetic: true, remaining: confirmed.remaining, spent: confirmed.days.at(-1).amount, flowCount: flowing.flow - baseline.flow });

  await selectPlatform(connection, "codex");
  await delay(450);
  const stopped = await stats();
  await delay(800);
  assert.equal((await stats()).step, stopped.step, "Sand kept advancing offscreen");
  await mode("reduce");
  await selectPlatform(connection, "workbuddy");
  await until(async () => (await stats()).still > stopped.still, "Reopening did not refresh the static sand");
  await click(".wb-hourglass");
  await delay(250);
  assert.equal((await stats()).tap, stopped.tap, "Reduced motion started the physics engine");
  // The runner itself can prefer reduced animation. Select both modes explicitly.
  await mode("no-preference");
  await until(() => connection.evaluate("!matchMedia('(prefers-reduced-motion: reduce)').matches"),
    "WebView2 did not restore standard animation");
  await click(".wb-hourglass");
  await until(async () => (await stats()).tap > stopped.tap, "A tap after restoring motion did not start the engine");
  await measurePanel(connection, 20, "workbuddy", report);
  await mode();
  await connection.invoke("disconnect_workbuddy");
  assert.equal(await credits(), null);
  await selectPlatform(connection, "codex");
  report.push({ check: "offscreen stop, reduced motion and disconnect", outcome: "passed", hiddenSteps: 0 });
  console.log("PASS [WorkBuddy] WebView2 observer replay, late matching charge, taps, switch, suspend and disconnect.");
}
