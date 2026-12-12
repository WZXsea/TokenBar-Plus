import type { SandFrame } from "./sand-motion";
import type { CreditSource, Rgb } from "./workbuddy";

export interface SandAnchor { x: number; y: number; radius: number }
export interface SandAnchors { upper?: SandAnchor; lower?: SandAnchor }

const width = 104, height = 128, rasterWidth = width * 2, rasterHeight = height * 2;
let artwork: ReturnType<typeof shapePaths> | undefined;

function shapePaths() {
  const bulb = new Path2D();
  for (let side of [1, -1]) {
    for (let i = 17; i <= 111; i++) {
      const y = side === 1 ? i : 128 - i;
      const t = Math.min(1, Math.max(0, Math.max(62 - y, y - 66) / 45));
      const x = 52 + side * (1.55 + 32.45 * t * (2 - t));
      if (side === 1 && i === 17) bulb.moveTo(x, y);
      else bulb.lineTo(x, y);
    }
  }
  bulb.closePath();
  const facet = new Path2D("M76 14 L96 13 L96 114 L74 114 Q85 96 62 76 Q85 99 65 110 L88 110 L88 19 Z");
  const glints = [new Path2D("M22 21 Q22.8 32.5 32 43 M35 47 L37 49"), new Path2D("M22.5 103 Q24 95 28 89")];
  const capSide = new Path2D("M12 14 L17 10 L87 10 L92 14 L90 17 L14 17 Z M12 114 L16 110 L88 110 L92 114 L90 118 L14 118 Z");
  const capFace = new Path2D("M12 14 L17 10 L87 10 L92 14 Z M12 114 L16 110 L88 110 L92 114 Z");
  const capGlints = new Path2D("M19 11.7 L48 11.7 M19 111.7 L39 111.7");
  return { bulb, facet, glints, capSide, capFace, capGlints };
}

function sandAnchor(occupancy: Uint8Array, from: number, to: number, visibleBottom = to + 1): SandAnchor | undefined {
  let cells = 0, sumY = 0;
  for (let y = from; y <= to; y++) {
    for (let x = 18; x <= 86; x++) if (occupancy[y * width + x] >= 2) { cells++; sumY += y; }
  }
  if (!cells) return undefined;
  const idealY = sumY / cells;
  for (const radius of [2.6, 1.9, 1.3, 1, .65]) {
    const range = Math.ceil(radius);
    const clearanceSquared = (radius + .5) ** 2;
    let best: SandAnchor | undefined;
    let nearest = Infinity;
    for (let y = Math.ceil(from + radius - .5); y <= Math.floor(visibleBottom - radius - .5); y++) {
      for (let x = 20; x <= 84; x++) {
        if (occupancy[y * width + x] < 2) continue;
        const distance = (x - 56) ** 2 + (y - idealY) ** 2;
        if (distance >= nearest) continue;
        let fits = true;
        for (let dy = -range; dy <= range && fits; dy++) {
          for (let dx = -range; dx <= range; dx++) {
            if (dx * dx + dy * dy <= clearanceSquared && occupancy[(y + dy) * width + x + dx] < 2) {
              fits = false;
              break;
            }
          }
        }
        if (fits) {
          nearest = distance;
          best = { x: x + .5, y: y + .5, radius };
        }
      }
    }
    if (best) return best;
  }
  return undefined;
}

export function createSandRenderer(canvas: HTMLCanvasElement) {
  artwork ??= shapePaths();
  const paths = artwork;
  canvas.width = rasterWidth;
  canvas.height = rasterHeight;
  const output = canvas.getContext("2d")!;
  output.setTransform(2, 0, 0, 2, 0, 0);
  output.lineJoin = "round";
  output.lineCap = "round";
  const raster = document.createElement("canvas");
  raster.width = rasterWidth;
  raster.height = rasterHeight;
  const ctx = raster.getContext("2d")!;
  const image = ctx.createImageData(rasterWidth, rasterHeight);
  const field = new Float32Array(rasterWidth * rasterHeight * 4);
  const occupancy = new Uint8Array(width * height);

  function add(index: number, weight: number, r: number, g: number, b: number) {
    field[index] += r * weight;
    field[index + 1] += g * weight;
    field[index + 2] += b * weight;
    field[index + 3] += weight;
  }

  return function render(frame: SandFrame | undefined, sources: CreditSource[], dark: boolean, partial: boolean): SandAnchors {
    field.fill(0);
    occupancy.fill(0);
    image.data.fill(0);
    if (frame?.count) {
      const fallback: Rgb = dark ? [183, 186, 171] : [155, 154, 140];
      const spent: Rgb = dark ? [232, 134, 150] : [181, 79, 97];
      const total = sources.reduce((sum, source) => sum + source.fraction, 0);
      let cumulative = 0;
      const layers = [...sources].reverse().map(source => {
        cumulative += source.fraction;
        return { end: cumulative / total, color: source.color };
      });
      const { grains, count } = frame;
      let upper = 0;
      for (let index = 0; index < count; index++) if (grains.getUint8(index * 16 + 14) === 0) upper++;
      let rank = 0, layer = 0, firstRow = rasterHeight, lastRow = 0;
      for (let index = 0; index < count; index++) {
        const offset = index * 16;
        const x = grains.getFloat32(offset, true), y = grains.getFloat32(offset + 4, true);
        const radius = grains.getFloat32(offset + 8, true);
        if (!(x >= 1 && x < width - 1 && y >= 1 && y < height - 1 && radius > 0)) continue;
        const id = grains.getUint16(offset + 12, true);
        const lower = grains.getUint8(offset + 14) !== 0;
        let color = spent;
        if (!lower) {
          const fraction = (rank++ + .5) / upper;
          while (layer + 1 < layers.length && fraction > layers[layer].end) layer++;
          color = layers[layer]?.color ?? fallback;
        }
        const rx = x * 2 - .5, ry = y * 2 - .5;
        const ix = Math.floor(rx), iy = Math.floor(ry);
        const dx = rx - ix, dy = ry - iy;
        const area = Math.PI * 4 * radius * radius;
        const seed = (Math.imul(id, 747796405) + 2891336453) >>> 0;
        const mineral = ((seed ^ (seed >>> 16)) & 255) / 255 * 54 - 27;
        const r = color[0] + mineral, g = color[1] + mineral, b = color[2] + mineral;
        const cell = (iy * rasterWidth + ix) * 4;
        add(cell, area * (1 - dx) * (1 - dy), r, g, b);
        add(cell + 4, area * dx * (1 - dy), r, g, b);
        add(cell + rasterWidth * 4, area * (1 - dx) * dy, r, g, b);
        add(cell + rasterWidth * 4 + 4, area * dx * dy, r, g, b);
        occupancy[Math.floor(y) * width + Math.floor(x)]++;
        firstRow = Math.min(firstRow, iy);
        lastRow = Math.max(lastRow, iy + 1);
      }
      for (let y = firstRow; y <= lastRow; y++) {
        for (let x = 0; x < rasterWidth; x++) {
          const index = (y * rasterWidth + x) * 4;
          const density = field[index + 3];
          if (!density) continue;
          const above = y > 0 ? field[index + 3 - rasterWidth * 4] : 0;
          const rim = Math.min(11, Math.max(-10, (density - above) * 12));
          image.data[index] = field[index] / density + rim;
          image.data[index + 1] = field[index + 1] / density + rim;
          image.data[index + 2] = field[index + 2] / density + rim;
          image.data[index + 3] = Math.min(1, density * 1.42) * (partial && y >= 128 ? .64 : 1) * 255;
        }
      }
    }
    ctx.putImageData(image, 0, 0);
    output.clearRect(0, 0, width, height);
    const ink = dark ? "#d1c2a9" : "#554b3e";
    const glass = dark ? "#344740" : "#e4efec";
    const edge = dark ? "#86a49c" : "#9ab7af";
    const light = dark ? "#c5dcd3" : "#fff";
    output.fillStyle = dark ? "#d1c2a918" : "#554b3e18";
    output.beginPath();
    output.ellipse(53, 119, 36, 2.2, 0, 0, Math.PI * 2);
    output.fill();
    output.fillStyle = glass;
    output.fill(paths.bulb);
    output.save();
    output.clip(paths.bulb);
    output.fillStyle = edge + "42";
    output.fill(paths.facet);
    output.drawImage(raster, 0, 0, width, height);
    output.strokeStyle = light + (dark ? "d5" : "da");
    output.lineWidth = 2.35;
    for (const glint of paths.glints) output.stroke(glint);
    output.restore();
    output.strokeStyle = ink;
    output.lineWidth = 1.65;
    output.stroke(paths.bulb);
    output.lineWidth = 1.45;
    output.fillStyle = dark ? "#806c50" : "#b18b55";
    output.fill(paths.capSide);
    output.stroke(paths.capSide);
    output.fillStyle = dark ? "#b09470" : "#e7c691";
    output.fill(paths.capFace);
    output.stroke(paths.capFace);
    output.lineWidth = 1.1;
    output.strokeStyle = dark ? "#ffe1aa" : "#ffe5b1";
    output.stroke(paths.capGlints);
    return { upper: sandAnchor(occupancy, 18, 60), lower: sandAnchor(occupancy, 69, 109, 109.2) };
  };
}
