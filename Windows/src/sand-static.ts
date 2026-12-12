import type { SandFrame } from "./sand-motion";
import { grainCapacity, type SandCounts } from "./workbuddy";

export function bulbHalfWidth(y: number): number {
  const t = Math.min(1, Math.max(0, Math.max(62 - y, y - 66) / 45));
  return 1.55 + 32.45 * t * (2 - t);
}

interface GrainSlot { x: number; y: number; depth: number }
let upperSlots: GrainSlot[] | undefined;
let lowerSlots: GrainSlot[] | undefined;

function packChamber(lower: boolean): GrainSlot[] {
  // Use the artwork coordinates and the same static packing as WorkBuddySand.cpp.
  const slots: GrainSlot[] = [];
  const spacing = .47;
  const floor = lower ? 108.76 : 63.69;
  const ceiling = lower ? 64.225 : 17.225;
  for (let row = 0; ; row++) {
    const y = floor - row * spacing * .8660254;
    if (y <= ceiling) break;
    const limit = bulbHalfWidth(y) - .44;
    const columns = Math.ceil(limit / spacing);
    for (let column = -columns; column <= columns; column++) {
      const x = (column + (row % 2) * .5) * spacing;
      if (Math.abs(x) <= limit) slots.push({ x, y, depth: floor - y + (lower ? .41 * Math.abs(x) : 0) });
    }
  }
  return slots.sort((a, b) => a.depth - b.depth || Math.abs(a.x) - Math.abs(b.x));
}

export function staticSandFrame({ upperCount, lowerCount }: SandCounts): SandFrame {
  if (upperCount > 0) upperSlots ??= packChamber(false);
  if (lowerCount > 0) lowerSlots ??= packChamber(true);
  const count = Math.min(upperCount + lowerCount, grainCapacity);
  const grains = new DataView(new ArrayBuffer(16 * count));
  for (let id = 0; id < count; id++) {
    const lower = id >= upperCount;
    const slot = lower ? lowerSlots![id - upperCount] : upperSlots![id];
    let seed = Math.imul(id + 413, 2654435761) >>> 0;
    seed = Math.imul(seed ^ seed >>> 16, 2246822519) >>> 0;
    const offset = id * 16;
    grains.setFloat32(offset, 52 + slot.x, true);
    grains.setFloat32(offset + 4, slot.y, true);
    grains.setFloat32(offset + 8, .225 * (.94 + .12 * (seed >>> 8) / 16777216), true);
    grains.setUint16(offset + 12, id, true);
    grains.setUint8(offset + 14, Number(lower));
  }
  return { active: false, count, grains };
}
