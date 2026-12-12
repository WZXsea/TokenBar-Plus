// Starts only a disposable ui-test binary and leaves the runner's profiles/settings intact.
import assert from "node:assert/strict";
import { copyFileSync, existsSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fixtureRoots, seedDashboard, verifyDashboard, verifyRelaunch } from "./dashboard.native.mjs";
import {
  childEnvironment, connect, evidence, launch, readRuntimeLog, requireIsolatedRunner,
  runtimeLog, stopOwnedProcess, until, waitForExit,
} from "./native-harness.mjs";
import { verifyTaskbar } from "./taskbar.native.mjs";
import { measurePanel, verifyWorkBuddy } from "./workbuddy.native.mjs";

requireIsolatedRunner();
const report = [];
const owned = [];
let connection;
let phase = "launch";
async function independent(check, run) {
  try {
    await run();
  } catch (error) {
    const reason = error.stack ?? String(error);
    report.push({ check, outcome: "failed", reason });
    console.error(reason);
  }
}
const configureRoots = env => {
  const roots = fixtureRoots();
  return {
    ...env, CODEX_HOME: roots.codex, CLAUDE_CONFIG_DIR: roots.claude, GROK_HOME: roots.grok,
    ANTIGRAVITY_HOME: roots.antigravity, ZCODE_DATA_BASE_DIR: roots.zcode, WORKBUDDY_CONFIG_DIR: roots.workbuddy,
  };
};
const start = (env, args) => {
  const process = launch(env, args);
  owned.push(process);
  return process;
};
const shown = connection => connection.invoke("plugin:window|is_visible", { label: "main" });

async function activate(connection, env) {
  await connection.invoke("set_pinned", { pinned: true });
  const activation = start(env, []);
  const outcome = await waitForExit(activation, 15_000, "Second launch did not forward to the resident instance");
  assert.equal(outcome.code, 0, activation.stderr);
  await until(() => shown(connection), "Second launch did not open the resident panel");
}

async function sendDestruction(connection, action) {
  // Release the WebView2 completion handler before closing its controller.
  await connection.evaluate(
    'void setTimeout(() => window.__TAURI_INTERNALS__.invoke("test_lifecycle_action", {action:' +
    JSON.stringify(action) + '}), 100)', false);
}

async function quit(connection, process) {
  await sendDestruction(connection, "quit");
  const outcome = await waitForExit(process, 12_000, "Explicit Quit did not terminate the isolated application");
  assert.equal(outcome.code, 0, process.stderr);
}

function checkNativeLogs(pid, cycles) {
  const events = readRuntimeLog().filter(event => event.pid === pid);
  assert(events.some(event => event.event === "primary-ready"), "Native evidence is missing primary-ready");
  assert(events.some(event => event.event === "settings-loaded" && !event.fields.loadError &&
    !event.fields.syncEnabled && !event.fields.syncTokenConfigured), "The real process did not load a clean, isolated configuration");
  assert.equal(events.filter(event => event.event === "panel-recreated").length, cycles);
  assert.equal(events.filter(event => event.event === "exit-requested" && event.fields.code === null && event.fields.prevented).length, cycles);
  assert(events.some(event => event.event === "panel-close-hidden"), "Missing native close-to-tray event");
  assert(events.some(event => event.event === "quit-selected"));
  assert(events.some(event => event.event === "exit"));
  assert(!events.some(event => event.event === "panic"));
}

try {
  const legacy = await seedDashboard();
  const env = configureRoots(childEnvironment());
  const resident = start(env, []);
  connection = await connect(resident);
  const initial = await connection.invoke("test_lifecycle_status");
  assert.equal(initial.panelExists, true);
  assert.equal(initial.trayExists, true, "The resident app did not create its tray object");
  await activate(connection, env);

  phase = "dashboard";
  await verifyDashboard(connection, legacy, report);
  await independent("Codex warm opens", () => measurePanel(connection, 10, "codex", report));
  await independent("WebView2 profile isolation", async () => {
    await connection.invoke("test_portal_directory");
    report.push({ check: "WebView2 profile isolation", outcome: "passed" });
  });
  await independent("WorkBuddy synthetic portal and native hourglass", async () => {
    try {
      await verifyWorkBuddy(connection, report);
    } finally {
      await connection.invoke("disconnect_workbuddy");
    }
  });

  phase = "close and recreate";
  await connection.invoke("test_lifecycle_action", { action: "close-panel" });
  await until(async () => !await shown(connection), "Closing the panel did not hide it");
  assert.equal(resident.result, undefined, "Closing the panel terminated the resident app");
  await connection.invoke("test_lifecycle_action", { action: "open-settings" });
  await until(() => connection.evaluate("!!document.querySelector('form [name=recentLimit]')"),
    "The tray settings action did not open its target view");
  assert.equal(await connection.invoke("consume_settings_request"), false);
  report.push({ check: "tray settings request consumed once", outcome: "passed" });
  const cycles = 3;
  for (let cycle = 0; cycle < cycles; cycle++) {
    const previousId = connection.id;
    await sendDestruction(connection, "destroy-panel");
    connection = await connect(resident, previousId);
    const status = await connection.invoke("test_lifecycle_status");
    assert.equal(status.pid, resident.child.pid);
    assert.equal(status.panelExists, true);
    assert.equal(status.trayExists, true);
    await activate(connection, env);
    await verifyRelaunch(connection);
  }

  phase = "taskbar";
  await independent("taskbar", () => verifyTaskbar(connection, resident.child.pid, report));

  phase = "quit and restart";
  await quit(connection, resident);
  checkNativeLogs(resident.child.pid, cycles);
  const relaunchEnv = configureRoots(childEnvironment());
  const fresh = start(relaunchEnv, ["--background"]);
  connection = await connect(fresh);
  await activate(connection, relaunchEnv);
  await verifyRelaunch(connection);
  await quit(connection, fresh);
  report.push({ check: "lifecycle and persisted layout", outcome: "passed", recreationCycles: cycles });
  console.log("PASS [lifecycle] Native close, three destroyed WebViews rebuilt, second-launch activation, quit, and full relaunch.");
  const skipped = report.some(check => check.outcome === "skipped");
  const failed = report.some(check => check.outcome === "failed");
  if (failed) process.exitCode = 1;
  writeFileSync(path.join(evidence, "native-report.json"),
    JSON.stringify({ outcome: failed ? "failed" : skipped ? "passed-with-skips" : "passed", checks: report }, null, 2) + "\n");
} catch (error) {
  report.push({ check: phase, outcome: "failed", reason: error.message });
  writeFileSync(path.join(evidence, "native-report.json"), JSON.stringify({ outcome: "failed", checks: report }, null, 2) + "\n");
  for (const process of owned) {
    const output = process.stderr || process.stdout;
    if (output) console.error(output);
  }
  throw error;
} finally {
  for (const process of owned.reverse()) stopOwnedProcess(process);
  if (existsSync(runtimeLog())) copyFileSync(runtimeLog(), path.join(evidence, "runtime.log"));
}
