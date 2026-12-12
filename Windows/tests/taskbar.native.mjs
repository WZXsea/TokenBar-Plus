// Real Explorer taskbar verification. The test runner owns both the UI process and its settings.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";
import { until } from "./native-harness.mjs";

const desktopScript = fileURLToPath(new URL("./desktop.native.ps1", import.meta.url));
const inspect = (args = []) => execFileSync("powershell.exe", [
  "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", desktopScript, ...args,
], { encoding: "utf8", windowsHide: true, timeout: 12_000, maxBuffer: 2 * 1024 * 1024 });
const desktop = () => JSON.parse(inspect());
const area = rect => (rect.right - rect.left) * (rect.bottom - rect.top);
const intersects = (a, b) => a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
const contained = (a, b) => a.left >= b.left && a.right <= b.right && a.top >= b.top && a.bottom <= b.bottom;
const shown = connection => connection.invoke("plugin:window|is_visible", { label: "main" });

const settingsForTest = {
  showClaude: true, showGrok: true, showAntigravity: false, showZcode: false, showWorkbuddy: false,
  taskbarTop: "todayTokens", taskbarBottom: "weeklyRemaining", taskbarSparkline: false, taskbarRotateModels: false,
};

function ownedButtons(windows, pid) {
  const host = windows.find(window => window.className === "TokenBarTaskbarWindow" && window.pid === pid);
  assert(host?.visible, "Native taskbar host must be visible");
  assert(host.exStyle & 0x80000, "The taskbar host must use layered composition");
  const vertical = host.rect.bottom - host.rect.top > host.rect.right - host.rect.left;
  const buttons = windows.filter(window =>
    window.parent === host.hwnd && window.pid === pid && window.className.toLowerCase() === "button" && window.visible);
  buttons.sort((a, b) => vertical ? a.rect.top - b.rect.top : a.rect.left - b.rect.left);
  return { host, buttons };
}

export async function verifyTaskbar(connection, pid, report) {
  async function verifyFallback(reason) {
    await connection.invoke("test_lifecycle_action", { action: "close-panel" });
    await until(async () => !await shown(connection), "Panel did not hide before testing the tray fallback");
    const state = await connection.invoke("test_lifecycle_status");
    assert.equal(state.trayExists, true);
    await connection.invoke("test_lifecycle_action", { action: "open-panel" });
    await until(() => shown(connection), "The tray Open action did not restore the panel");
    report.push({ check: "tray Open fallback", outcome: "passed" });
    report.push({ check: "physical taskbar", outcome: "skipped", reason });
    console.log("PASS [tray Open action] SKIP [physical taskbar] " + reason);
  }
  const preflight = desktop();
  if (!preflight.reason && process.env.RUNNER_ENVIRONMENT !== "github-hosted") {
    preflight.reason = "Physical input is limited to the disposable GitHub-hosted runner.";
  }
  if (preflight.reason) {
    return verifyFallback(preflight.reason);
  }

  const original = (await connection.invoke("get_dashboard")).settings;
  const save = settings => connection.invoke("save_settings", { settings, syncToken: null });
  const taskbar = () => connection.invoke("get_taskbar_status");
  const attach = (expected = () => true) => until(async () => {
    const status = await taskbar();
    return status.attached && status.painted && expected(status.platforms) && status;
  }, "A usable Explorer taskbar was present, but TokenBar did not attach and paint");
  async function disable() {
    await save({ ...original, taskbarEnabled: false });
    await until(async () => {
      const status = await taskbar();
      return !status.attached && status.segmentCount === 0;
    }, "The disabled taskbar left a native hit target");
  }
  try {
    await connection.invoke("set_pinned", { pinned: true });
    await disable();
    const baseline = desktop();
    assert(!baseline.reason, baseline.reason);
    const shell = baseline.windows[0];
    const untouched = baseline.windows.filter(window =>
      window.visible && window.pid !== shell.pid && window.pid !== pid &&
      area(window.rect) > 0 && intersects(window.rect, shell.rect));

    await save({ ...original, ...settingsForTest, taskbarEnabled: true, taskbarPlatform: "codex" });
    const status = await until(async () => {
      const current = await taskbar();
      if (!current.attached && current.message?.includes("空位不足")) return current;
      return current.attached && current.painted && current.platforms.length === 1 && current.platforms[0] === "codex" && current;
    }, "Explorer has a taskbar but TokenBar reported neither a rendered column nor a lack of space");
    if (!status.attached) {
      assert.equal(status.segmentCount, 0);
      await verifyFallback(status.message);
      return;
    }
    assert.deepEqual(status.platforms, ["codex"]);
    assert(contained(status.rect, status.taskbarRect));
    if (!await shown(connection)) {
      await connection.invoke("test_taskbar_click", { index: 0 });
      await until(() => shown(connection), "The real BUTTON did not open the panel");
    }
    await connection.invoke("set_active_platform", { platform: "codex" });
    await connection.invoke("test_taskbar_click", { index: 0 });
    await until(async () => !await shown(connection), "A second click on Codex failed to hide the panel");
    await connection.invoke("test_taskbar_click", { index: 0 });
    await until(() => shown(connection), "Button activation did not reopen the panel");

    await disable();
    await save({ ...original, ...settingsForTest, taskbarEnabled: true, taskbarPlatform: "all" });
    let visible = await attach();
    assert(visible.platforms.every(platform => ["codex", "claude", "grok"].includes(platform)));
    const fittedColumns = visible.segmentCount;
    if (!visible.platforms.includes("claude")) {
      // A crowded taskbar may fit one column. Exercise the real Claude button in its single-platform mode.
      await save({ ...original, ...settingsForTest, taskbarEnabled: true, taskbarPlatform: "claude" });
      visible = await attach(platforms => platforms.length === 1 && platforms[0] === "claude");
      assert.deepEqual(visible.platforms, ["claude"]);
    }
    const placed = desktop();
    assert(!placed.reason, placed.reason);
    assert.equal(placed.windows[0].hwnd, shell.hwnd, "Explorer restarted during the geometry check");
    const { host, buttons } = ownedButtons(placed.windows, pid);
    assert(contained(host.rect, placed.windows[0].rect), "Native host extends outside the taskbar");
    assert.equal(buttons.length, visible.platforms.length);
    for (const other of untouched) {
      const current = placed.windows.find(window => window.hwnd === other.hwnd);
      assert(current, "An existing taskbar window disappeared during verification");
      assert.deepEqual(current.rect, other.rect, "An existing taskbar window moved or resized");
      assert(!intersects(host.rect, current.rect), "Native host overlaps an existing taskbar window");
    }
    const button = buttons[visible.platforms.indexOf("claude")];
    assert(button && contained(button.rect, host.rect));
    assert.equal(button.hitAtCenter, button.hwnd, "Another window covers the Claude button's physical click point");
    const { left, top, right, bottom } = button.rect;
    inspect(["-Mode", "click", "-OwnerPid", String(pid), "-WindowId", String(button.hwnd),
      "-X", String(Math.floor((left + right) / 2)), "-Y", String(Math.floor((top + bottom) / 2))]);
    await until(async () => await connection.invoke("get_active_platform") === "claude" &&
      await connection.evaluate("document.querySelector('.provider-tabs [aria-pressed=true]')?.dataset.focusId === 'claude'"),
    "The physical Claude click did not switch the native and webview panels together");
    await until(() => shown(connection), "The physical click did not leave the Claude panel visible");

    await disable();
    await save({ ...original, ...settingsForTest, taskbarEnabled: true, taskbarPlatform: "claude", taskbarTop: "hidden" });
    const oneRow = await attach(platforms => platforms.length === 1 && platforms[0] === "claude");
    assert.deepEqual(oneRow.platforms, ["claude"]);
    await disable();
    report.push({ check: "physical taskbar", outcome: "passed", fittedColumns });
    console.log("PASS [physical taskbar] Explorer geometry, real click, native/WebView switching, and disable cleanup.");
  } finally {
    await save(original);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  console.error("Invoke this check through Windows/scripts/Test-TokenBarNative.ps1 to isolate the process and profile.");
  process.exitCode = 1;
}
