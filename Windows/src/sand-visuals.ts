import { svg } from "./dom";
import type { SandAnchor, SandAnchors } from "./sand-render";

export function sandLeaders(scene: HTMLElement, glass: HTMLElement, upper: HTMLElement, lower: HTMLElement) {
  const layer = svg("svg", { class: "wb-leaders", "aria-hidden": "true" });
  function leader() {
    const group = svg("g", { visibility: "hidden" });
    const edge = svg("polyline", { class: "wb-leader-outline" });
    const white = svg("polyline", { class: "wb-leader-line" });
    const endpoint = svg("circle", { class: "wb-leader-dot" });
    group.append(edge, white, endpoint);
    layer.append(group);
    return { group, edge, white, endpoint };
  }
  const upperLine = leader(), lowerLine = leader();
  let frame = 0;
  let startedAt: number | undefined;
  let anchors: SandAnchors = {};
  const duration = 490;

  function drawLine(line: typeof upperLine, anchor: SandAnchor | undefined, baseline: number, progress: number, bounds: DOMRect, glassRect: DOMRect) {
    if (!anchor || progress < 0 || !bounds.width) {
      line.group.setAttribute("visibility", "hidden");
      return;
    }
    const scale = glassRect.width / 104;
    const x = glassRect.left - bounds.left + anchor.x * scale;
    const y = glassRect.top - bounds.top + anchor.y * scale;
    const elbow = Math.max(x + 16, glassRect.right - bounds.left - glassRect.width * .2);
    function eased(value: number) {
      const p = Math.min(1, Math.max(0, value));
      return p * (2 - p);
    }
    const diagonal = eased((progress - .06) / .28);
    const horizontal = eased((progress - .34) / .66);
    const endX = progress < .34 ? x + (elbow - x) * diagonal : elbow + (bounds.width - 1 - elbow) * horizontal;
    const endY = progress < .34 ? y + (baseline - y) * diagonal : baseline;
    const points = progress < .34 ? x + "," + y + " " + endX + "," + endY
      : x + "," + y + " " + elbow + "," + baseline + " " + endX + "," + endY;
    line.group.setAttribute("visibility", "visible");
    line.edge.setAttribute("points", points);
    line.white.setAttribute("points", points);
    line.endpoint.setAttribute("cx", String(x));
    line.endpoint.setAttribute("cy", String(y));
    line.endpoint.setAttribute("r", String(anchor.radius * scale));
  }
  function draw(time: number) {
    frame = 0;
    if (!scene.isConnected || !scene.clientWidth) return;
    const bounds = scene.getBoundingClientRect(), glassRect = glass.getBoundingClientRect();
    const progress = startedAt == null ? 2 : Math.max(0, (time - startedAt) / duration);
    drawLine(upperLine, anchors.upper, upper.getBoundingClientRect().bottom - bounds.top + 2, progress, bounds, glassRect);
    drawLine(lowerLine, anchors.lower, lower.getBoundingClientRect().bottom - bounds.top + 3, progress - (anchors.upper ? 1 : 0), bounds, glassRect);
    if (progress < 2) frame = requestAnimationFrame(draw);
  }
  function refresh() {
    if (frame) cancelAnimationFrame(frame);
    draw(performance.now());
  }
  return {
    layer, refresh,
    update(value: SandAnchors, enter: boolean) {
      if (enter && (value.upper || value.lower)) startedAt = performance.now();
      anchors = value;
      refresh();
    },
    stop() {
      cancelAnimationFrame(frame);
      frame = 0;
      startedAt = undefined;
    },
    clear() {
      anchors = {};
      startedAt = undefined;
      refresh();
    },
  };
}

const smooth = (value: number) => {
  const t = Math.max(0, Math.min(1, value));
  return t * t * (3 - 2 * t);
};

const maskCount = 18;
const maskCache: string[] = [];

function textureMask(index: number): string {
  if (index >= maskCount) return "";
  if (maskCache[index] !== undefined) return maskCache[index];
  const canvas = document.createElement("canvas");
  canvas.width = 169;
  canvas.height = 34;
  const context = canvas.getContext("2d")!;
  const pixels = context.createImageData(canvas.width, canvas.height);
  const density = smooth(index / maskCount);
  for (let i = 0; i < canvas.width * canvas.height; i++) {
    const x = (i % canvas.width) * 2 / 1.5, y = Math.floor(i / canvas.width) * 2 / 1.5;
    const patch = .5 + .24 * Math.sin(x / 8.1 + Math.sin(y / 7.4)) + .19 * Math.cos(y / 5.7 - x / 14);
    const seed = Math.imul(i + 2891336453, 2891336453) >>> 0;
    const noise = ((seed ^ (seed >>> 16)) & 0xffff) / 65535;
    const grain = .62 * patch + .38 * noise;
    const fibre = smooth((density * 1.32 - grain) / .32);
    pixels.data[i * 4 + 3] = 255 * (.33 * density + .67 * fibre);
  }
  context.putImageData(pixels, 0, 0);
  return maskCache[index] = 'url("' + canvas.toDataURL() + '")';
}

export function faceWipe(face: HTMLElement, show: (parts: boolean) => void) {
  let position = 0, target = 0;
  let frame = 0;
  function apply(value: number) {
    position = value;
    show(position >= .5);
    const density = Math.round(maskCount * Math.abs(2 * position - 1));
    face.style.maskImage = textureMask(density);
  }
  return {
    set(parts: boolean, animated: boolean) {
      target = parts ? 1 : 0;
      cancelAnimationFrame(frame);
      if (!animated || target === position) {
        apply(target);
        return;
      }
      const from = position, to = target, start = performance.now();
      const duration = 780 * Math.abs(to - from);
      function tick(now: number) {
        const fraction = Math.min(1, (now - start) / duration);
        apply(from + (to - from) * fraction);
        if (fraction < 1) frame = requestAnimationFrame(tick);
      }
      frame = requestAnimationFrame(tick);
    },
  };
}
