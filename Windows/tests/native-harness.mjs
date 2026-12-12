// The parent owns the isolated process and speaks to its WebView2 controller over stdin.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createInterface } from "node:readline";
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

export const userHome = () => path.join(root, "home");
// The shell may resolve LocalAppData through %USERPROFILE% instead of
// %LOCALAPPDATA%. Both must select the same, already existing test folder.
export const localData = () => path.join(userHome(), "AppData", "Local");
export const runtimeLog = () => path.join(localData(), "com.wuruoye.tokenbar.windows", "logs", "runtime.log");

export function settingsDirectories() {
  return [...new Set([localData(), process.env.TOKENBAR_NATIVE_KNOWN_LOCAL].filter(Boolean))]
    .map(base => path.join(base, identifier));
}

export function childEnvironment() {
  const safe = new Set([
    "systemroot", "windir", "systemdrive", "comspec", "path", "pathext", "programdata",
    "programfiles", "programfiles(x86)", "programw6432", "processor_architecture",
    "number_of_processors", "computername", "username", "userdomain", "psmodulepath",
  ]);
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => safe.has(key.toLowerCase())));
  const appdata = path.join(userHome(), "AppData", "Roaming");
  const temp = path.join(root, "temp");
  const antigravityLogs = path.join(root, "empty-antigravity-logs");
  for (const folder of [localData(), userHome(), appdata, path.join(userHome(), "AppData", "LocalLow"), temp, antigravityLogs]) {
    mkdirSync(folder, { recursive: true });
  }
  return {
    ...env, LOCALAPPDATA: localData(), APPDATA: appdata, HOME: userHome(), USERPROFILE: userHome(),
    TEMP: temp, TMP: temp, ANTIGRAVITY_LOG_DIR: antigravityLogs,
    CODEX_CLI_PATH: path.join(root, "test-quota.exe"),
    HTTP_PROXY: "http://127.0.0.1:9", HTTPS_PROXY: "http://127.0.0.1:9",
    ALL_PROXY: "http://127.0.0.1:9", NO_PROXY: "localhost,127.0.0.1",
    WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: "--disable-background-networking",
    TOKENBAR_VERIFICATION_ID: identifier,
  };
}

export function launch(env, args) {
  const child = spawn(binary, args, {
    cwd: root, env, windowsHide: true, stdio: ["pipe", "pipe", "pipe"],
  });
  const append = (_, next) => (_ + next).slice(-20_000);
  let stderr = "", stdout = "", result;
  child.stderr.on("data", next => { stderr = append(stderr, next); });
  let sequence = 0;
  const pending = new Map();
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
  lines.on("line", line => {
    if (!line.startsWith("TOKENBAR_TEST ")) {
      stdout = append(stdout, line);
      return;
    }
    const response = JSON.parse(line.slice("TOKENBAR_TEST ".length));
    const entry = pending.get(response.id);
    if (!entry) return;
    clearTimeout(entry.timer);
    pending.delete(response.id);
    if (response.error) entry.reject(new Error(response.error));
    else entry.resolve(response.result);
  });
  const close = () => {
    for (const entry of pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(new Error("Native test process closed"));
    }
    pending.clear();
  };
  child.stdin.on("error", close);
  lines.once("close", close);
  function rpc(method, params) {
    return new Promise((resolve, reject) => {
      if (result || !child.stdin.writable) return reject(new Error("Native test process unavailable"));
      const id = ++sequence;
      const timer = setTimeout(() => { pending.delete(id); reject(new Error("No WebView2 response for " + method)); }, 15000);
      pending.set(id, { resolve, reject, timer });
      child.stdin.write(JSON.stringify({ id, method, params }) + "\n");
    });
  }
  const exit = new Promise(resolve => {
    child.once("error", error => { result = { error: error.message }; resolve(result); });
    child.once("exit", (code, signal) => { result = { code, signal }; resolve(result); });
  });
  return { child, exit, rpc, get result() { return result; }, get stderr() { return stderr; }, get stdout() { return stdout; } };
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

export async function connect(owned, previousId) {
  const { rpc } = owned;
  async function evaluate(expression, awaitPromise = true) {
    const response = await rpc("Runtime.evaluate", { expression, awaitPromise, returnByValue: true });
    if (response.exceptionDetails) {
      const exception = response.exceptionDetails.exception;
      throw new Error(exception?.description ?? exception?.value ?? response.result?.description
        ?? response.result?.value ?? response.exceptionDetails.text);
    }
    if (!response.result) throw new Error("Runtime did not provide a result");
    return response.result.value;
  }
  const invoke = (name, args = {}) => evaluate("window.__TAURI_INTERNALS__.invoke(" + JSON.stringify(name) + "," + JSON.stringify(args)
    + ").catch(reason => {throw new Error(" + JSON.stringify(name + ": ") + " + String(reason))})");
  let diagnostic = "empty";
  const id = await until(async () => {
    if (owned.result) throw new Error("The isolated TokenBar process exited: " + JSON.stringify(owned.result) + "\n" + owned.stderr);
    try {
      const page = await evaluate("({loaded:document.readyState, title:document.title, start:performance.timeOrigin, ipc:!!window.__TAURI_INTERNALS__?.invoke})");
      diagnostic = JSON.stringify(page);
      if (page.title !== "TokenBar" || !page.ipc || page.start === previousId) return false;
      const status = await invoke("test_lifecycle_status");
      assert.equal(status.pid, owned.child.pid, "Verification is not attached to the isolated process");
      return page.start;
    } catch (error) {
      diagnostic = error.message;
      return false;
    }
  }, "Waiting for the isolated TokenBar panel", 35000).catch(error => {
    throw new Error(error.message + " / " + diagnostic + " / " + owned.stderr.slice(-500));
  });
  return { id, invoke, rpc, evaluate };
}

export function readRuntimeLog() {
  return readFileSync(runtimeLog(), "utf8").trim().split(/\r?\n/).filter(Boolean).map(JSON.parse);
}
