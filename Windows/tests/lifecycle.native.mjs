// Starts only a disposable ui-test binary and leaves the runner's profiles/settings intact.
import assert from "node:assert/strict";
import { copyFileSync, existsSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fixtureRoots, seedDashboard, verifyDashboard, verifyRelaunch } from "./dashboard.native.mjs";
import {
  childEnvironment, connect, evidence, freePort, launch, readRuntimeLog, requireIsolatedRunner,
  root, runtimeLog, stopOwnedProcess, until, waitForExit,
} from "./native-harness.mjs";
import { verifyTaskbar } from "./taskbar.native.mjs";

requireIsolatedRunner();
const report = [];
const owned = [];
let connection;
let phase = "launch";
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
  try {
    await connection.evaluate(
      'void window.__TAURI_INTERNALS__.invoke("test_lifecycle_action", {action:' + JSON.stringify(action) + '}).catch(() => {})',
      false);
  } catch (error) {
    if (!/^(Panel closed|Execution context was destroyed|Cannot find context with specified id)/.test(error.message)) throw error;
  }
}

async function quit(connection, process, port) {
  await sendDestruction(connection, "quit");
  const outcome = await waitForExit(process, 12_000, "Explicit Quit did not terminate the isolated application");
  assert.equal(outcome.code, 0, process.stderr);
  connection.socket.close();
  await until(async () => {
    try {
      await fetch("http://127.0.0.1:" + port + "/json/version", { signal: AbortSignal.timeout(700) });
      return false;
    } catch {
      return true;
    }
  }, "The temporary WebView2 debugging endpoint remained reachable after Quit", 8000);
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
  const port = await freePort();
  const env = configureRoots(childEnvironment(port));
  const resident = start(env, ["--background"]);
  connection = await connect(resident, port);
  const initial = await connection.invoke("test_lifecycle_status");
  assert.equal(initial.panelExists, true);
  assert.equal(initial.trayExists, true, "The resident app did not create its tray object");
  await activate(connection, env);

  phase = "dashboard";
  await verifyDashboard(connection, legacy, report);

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
    connection.socket.close();
    connection = await connect(resident, port, previousId);
    const status = await connection.invoke("test_lifecycle_status");
    assert.equal(status.pid, resident.child.pid);
    assert.equal(status.panelExists, true);
    assert.equal(status.trayExists, true);
    await activate(connection, env);
    await verifyRelaunch(connection);
  }

  phase = "taskbar";
  await verifyTaskbar(connection, resident.child.pid, report);

  phase = "quit and restart";
  await quit(connection, resident, port);
  checkNativeLogs(resident.child.pid, cycles);
  const relaunchPort = await freePort();
  const relaunchEnv = { ...configureRoots(childEnvironment(relaunchPort)), WEBVIEW2_USER_DATA_FOLDER: path.join(root, "webview-relaunch") };
  const fresh = start(relaunchEnv, ["--background"]);
  connection = await connect(fresh, relaunchPort);
  await activate(connection, relaunchEnv);
  await verifyRelaunch(connection);
  await quit(connection, fresh, relaunchPort);
  report.push({ check: "lifecycle and persisted layout", outcome: "passed", recreationCycles: cycles });
  console.log("PASS [lifecycle] Native close, three destroyed WebViews rebuilt, second-launch activation, quit, and full relaunch.");
  const skipped = report.some(check => check.outcome === "skipped");
  writeFileSync(path.join(evidence, "native-report.json"),
    JSON.stringify({ outcome: skipped ? "passed-with-skips" : "passed", checks: report }, null, 2) + "\n");
} catch (error) {
  report.push({ check: phase, outcome: "failed", reason: error.message });
  writeFileSync(path.join(evidence, "native-report.json"), JSON.stringify({ outcome: "failed", checks: report }, null, 2) + "\n");
  for (const process of owned) {
    const output = process.stderr || process.stdout;
    if (output) console.error(output);
  }
  throw error;
} finally {
  connection?.socket.close();
  for (const process of owned.reverse()) stopOwnedProcess(process);
  if (existsSync(runtimeLog())) copyFileSync(runtimeLog(), path.join(evidence, "runtime.log"));
}
