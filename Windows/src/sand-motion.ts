import { grainCapacity, type SandCounts } from "./workbuddy";

export type SandAction = "still" | "tap" | "flow" | "step" | "close";
export interface SandRequest extends SandCounts {
  sessionId: string;
  action: SandAction;
  elapsedMs: number;
  targetLower?: number;
}
export interface SandFrame {
  active: boolean;
  count: number;
  grains: DataView;
}
export type SandInvoke = (request: SandRequest) => Promise<ArrayBuffer>;

export function decodeSandFrame(buffer: ArrayBuffer): SandFrame {
  const view = new DataView(buffer);
  if (view.byteLength < 4 || view.getUint8(0) !== 1 || view.getUint8(1) > 1) throw new Error("沙漏帧头无效");
  const count = view.getUint16(2, true);
  if (count > grainCapacity || view.byteLength !== 4 + count * 16) throw new Error("沙漏帧长度无效");
  return { active: view.getUint8(1) === 1, count, grains: new DataView(buffer, 4) };
}

export function createSandMotion(invoke: SandInvoke, frame: (data: SandFrame) => void, unavailable: () => void) {
  let session: string | undefined;
  let counts: SandCounts | undefined;
  let epoch = 0;
  let nextStill: SandRequest | undefined;
  let nextFlow: SandRequest | undefined;
  let taps = 0;
  let running = false;
  let lastFrameAt = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let inFlight = false;
  const closing: string[] = [];
  const frameInterval = 1000 / 24;

  function stopTimer() {
    clearTimeout(timer);
    timer = undefined;
  }

  async function drain() {
    if (inFlight) return;
    stopTimer();
    const closed = closing.shift();
    let command: SandRequest | undefined;
    if (closed) {
      command = { sessionId: closed, action: "close", upperCount: 0, lowerCount: 0, elapsedMs: 0 };
    } else if (session && counts) {
      if (nextStill) {
        command = nextStill;
        nextStill = undefined;
      } else if (nextFlow) {
        command = nextFlow;
        nextFlow = undefined;
      } else if (taps > 0) {
        taps--;
        command = { ...counts, sessionId: session, action: "tap", elapsedMs: 0 };
      } else if (running) {
        const time = performance.now();
        const elapsed = time - lastFrameAt;
        if (elapsed < frameInterval - 1) {
          timer = setTimeout(() => { void drain(); }, frameInterval - elapsed);
          return;
        }
        command = { ...counts, sessionId: session, action: "step", elapsedMs: Math.min(150, elapsed) };
      }
    }
    if (!command) return;
    inFlight = true;
    const requestEpoch = epoch;
    const sentAt = performance.now();
    try {
      const buffer = await invoke(command);
      if (command.action !== "close" && session === command.sessionId && epoch === requestEpoch) {
        const value = decodeSandFrame(buffer);
        running = value.active;
        lastFrameAt = sentAt;
        frame(value);
      }
    } catch {
      if (command.action !== "close" && session === command.sessionId && epoch === requestEpoch) {
        running = false;
        nextFlow = undefined;
        taps = 0;
        unavailable();
      }
    } finally {
      inFlight = false;
      void drain();
    }
  }

  function release() {
    if (!session) return;
    closing.push(session);
    session = undefined;
    counts = undefined;
    nextStill = undefined;
    nextFlow = undefined;
    running = false;
    taps = 0;
    epoch++;
    void drain();
  }

  return {
    still(next: SandCounts) {
      session ??= crypto.randomUUID();
      counts = next;
      epoch++;
      nextFlow = undefined;
      running = false;
      nextStill = { ...next, sessionId: session, action: "still", elapsedMs: 0 };
      void drain();
    },
    tap() {
      if (!session || !counts || counts.upperCount + counts.lowerCount === 0) return;
      taps++;
      void drain();
    },
    flow(from: SandCounts, to: SandCounts) {
      if (!session) return;
      counts = to;
      // Several verified charge observations may arrive during the same transfer.
      // Retain the existing physical world and raise its target.
      nextFlow = { ...(nextFlow ?? from), sessionId: session, action: "flow", elapsedMs: 0, targetLower: to.lowerCount };
      void drain();
    },
    release,
  };
}
