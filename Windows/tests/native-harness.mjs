// Loopback CDP and process ownership shared by the Windows native checks.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createServer } from "node:net";
import { setTimeout as delay } from "node:timers/promises";
import { mkdirSync, readFileSync } from "node:fs";
import path from "node:path";

export const root = process.env.TOKENBAR_NATIVE_RUN_DIR;
export const binary = process.env.TOKENBAR_NATIVE_EXE;
export const evidence = process.env.TOKENBAR_NATIVE_EVIDENCE;
export const identifier = process.env.TOKENBAR_NATIVE_IDENTIFIER;

export function requireIsolatedRunner() {
  assert.equal(process.platform, "win32");
  assert.equal(process.env.GITHUB_ACTIONS, "true");
  assert.match(identifier ?? "", /^com\.wuruoye\.tokenbar\.native\.test\.[a-f0-9]{32}$/);
  assert.equal(path.basename(root ?? ""), identifier);
  assert.equal(path.dirname(root), path.resolve(process.env.RUNNER_TEMP));
  assert.equal(binary, path.join(root, "tokenbar-native-test.exe"));
}

export async function until(check, message, timeout = 25_000) {
  const end = Date.now() + timeout;
  do {
    const value = await check();
    if (value) return value;
    if (Date.now() < end) await delay(150);
  } while (Date.now() < end);
  throw new Error(message);
}

export async function freePort() {
  const server = createServer();
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  const result = server.address().port;
  await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
  return result;
}

export const userHome = () => path.join(root, "home");
// The shell may resolve LocalAppData through %USERPROFILE% instead of
// %LOCALAPPDATA%. Both must select the same, already existing test folder.
export const localData = () => path.join(userHome(), "AppData", "Local");
export const runtimeLog = () => path.join(localData(), "com.wuruoye.tokenbar.windows", "logs", "runtime.log");

export function settingsDirectories() {
  return [...new Set([localData(), process.env.TOKENBAR_NATIVE_KNOWN_LOCAL].filter(Boolean))]
    .map(base => path.join(base, identifier));
}

export function childEnvironment(port) {
  const safe = new Set([
    "systemroot", "windir", "systemdrive", "comspec", "path", "pathext", "programdata",
    "programfiles", "programfiles(x86)", "programw6432", "processor_architecture",
    "number_of_processors", "computername", "username", "userdomain", "psmodulepath",
  ]);
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => safe.has(key.toLowerCase())));
  const appdata = path.join(userHome(), "AppData", "Roaming");
  const temp = path.join(root, "temp");
  const webview = path.join(root, "webview");
  const antigravityLogs = path.join(root, "empty-antigravity-logs");
  for (const folder of [localData(), userHome(), appdata, path.join(userHome(), "AppData", "LocalLow"), temp, webview, antigravityLogs]) {
    mkdirSync(folder, { recursive: true });
  }
  return {
    ...env, LOCALAPPDATA: localData(), APPDATA: appdata, HOME: userHome(), USERPROFILE: userHome(),
    TEMP: temp, TMP: temp, ANTIGRAVITY_LOG_DIR: antigravityLogs,
    CODEX_CLI_PATH: path.join(root, "tokenbar-helper.exe"),
    HTTP_PROXY: "http://127.0.0.1:9", HTTPS_PROXY: "http://127.0.0.1:9",
    ALL_PROXY: "http://127.0.0.1:9", NO_PROXY: "localhost,127.0.0.1",
    WEBVIEW2_USER_DATA_FOLDER: webview,
    WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:
      "--remote-debugging-address=127.0.0.1 --remote-debugging-port=" + port + " --disable-background-networking",
  };
}

export function launch(env, args) {
  const child = spawn(binary, args, {
    cwd: root, env, windowsHide: true, stdio: ["ignore", "pipe", "pipe"],
  });
  const append = (_, next) => (_ + next).slice(-20_000);
  let stderr = "", stdout = "", result;
  child.stderr.on("data", next => { stderr = append(stderr, next); });
  child.stdout.on("data", next => { stdout = append(stdout, next); });
  const exit = new Promise(resolve => {
    child.once("error", error => { result = { error: error.message }; resolve(result); });
    child.once("exit", (code, signal) => { result = { code, signal }; resolve(result); });
  });
  return { child, exit, get result() { return result; }, get stderr() { return stderr; }, get stdout() { return stdout; } };
}

export function stopOwnedProcess(owned) {
  if (!owned?.child.pid || owned.result) return;
  try {
    execFileSync("taskkill.exe", ["/PID", String(owned.child.pid), "/T", "/F"], { windowsHide: true, timeout: 8000, stdio: "ignore" });
  } catch {
    if (owned.child.exitCode === null) owned.child.kill();
  }
}

export async function waitForExit(owned, timeout, message) {
  const controller = new AbortController();
  try {
    return await Promise.race([
      owned.exit,
      delay(timeout, undefined, { signal: controller.signal }).then(() => { throw new Error(message); }),
    ]);
  } finally {
    controller.abort();
  }
}

export async function connect(owned, port, previousId) {
  const address = "http://127.0.0.1:" + port;
  const page = await until(async () => {
    if (owned.result) throw new Error("The isolated TokenBar process exited before CDP opened: " + JSON.stringify(owned.result) + "\n" + owned.stderr);
    try {
      const result = await fetch(address + "/json/list", { signal: AbortSignal.timeout(1500) });
      const pages = await result.json();
      return pages.find(page => page.id !== previousId && page.title === "TokenBar" &&
        /^https?:\/\/tauri\.localhost\/$/.test(page.url));
    } catch {
      return undefined;
    }
  }, previousId ? "Panel WebView was not recreated" : "The isolated TokenBar WebView never exposed CDP");
  const debuggerURL = new URL(page.webSocketDebuggerUrl);
  assert.equal(debuggerURL.protocol, "ws:");
  assert(["127.0.0.1", "localhost", "[::1]"].includes(debuggerURL.hostname));
  assert.equal(debuggerURL.port, String(port));
  assert.equal(debuggerURL.pathname, "/devtools/page/" + page.id);
  const socket = new WebSocket(debuggerURL);
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => { socket.close(); reject(new Error("CDP handshake timed out")); }, 5000);
    socket.onopen = () => { clearTimeout(timer); resolve(); };
    socket.onerror = () => { clearTimeout(timer); reject(new Error("CDP connection failed")); };
  });
  let sequence = 0;
  const pending = new Map();
  socket.onmessage = event => {
    const value = JSON.parse(String(event.data));
    const entry = pending.get(value.id);
    if (!entry) return;
    pending.delete(value.id);
    clearTimeout(entry.timer);
    if (value.error) entry.reject(new Error(value.error.message)); else entry.resolve(value.result);
  };
  socket.onclose = () => {
    for (const entry of pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(new Error("Panel closed"));
    }
    pending.clear();
  };
  function rpc(method, params) {
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      const timer = setTimeout(() => { pending.delete(id); reject(new Error("CDP timeout: " + method)); }, 15_000);
      pending.set(id, { resolve, reject, timer });
      socket.send(JSON.stringify({ id, method, params }));
    });
  }
  async function evaluate(expression, awaitPromise = true) {
    const response = await rpc("Runtime.evaluate", { expression, awaitPromise, returnByValue: true });
    if (response.exceptionDetails) throw new Error(response.result?.description || response.exceptionDetails.text);
    return response.result.value;
  }
  const invoke = (name, args = {}) => evaluate("window.__TAURI_INTERNALS__.invoke(" + JSON.stringify(name) + "," + JSON.stringify(args) + ")");
  try {
    const status = await invoke("test_lifecycle_status");
    assert.equal(status.pid, owned.child.pid, "CDP is not attached to the isolated test process");
  } catch (error) {
    socket.close();
    throw error;
  }
  return { id: page.id, socket, invoke, rpc, evaluate };
}

export function readRuntimeLog() {
  return readFileSync(runtimeLog(), "utf8").trim().split(/\r?\n/).filter(Boolean).map(JSON.parse);
}
