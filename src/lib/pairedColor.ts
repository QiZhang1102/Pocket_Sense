import type { RGB } from "./color";
import type { PixelImage, Rect } from "./sampling";

export type PhotoPair = ReturnType<typeof preparePair>;
type Patch = { x: number; y: number; lit: number[]; base: number[] };
type Offset = { x: number; y: number };
const channels = (rgb: RGB) => [rgb.r, rgb.g, rgb.b];
const median = (values: number[]) => {
  const sorted = [...values].sort((a, b) => a - b);
  return (
    (sorted[Math.floor((sorted.length - 1) / 2)] +
      sorted[Math.floor(sorted.length / 2)]) /
    2
  );
};

function pixel(image: PixelImage, x: number, y: number) {
  const index = (y * image.width + x) * 4;
  return Array.from(image.data.subarray(index, index + 3));
}

// Match edge directions instead of brightness. This handles small translations only.
function matchFrames(lit: PixelImage, base: PixelImage): Offset | null {
  const step = Math.max(1, Math.floor(Math.min(lit.width, lit.height) / 100));
  const luminance = (image: PixelImage, x: number, y: number) => {
    const i = (y * image.width + x) * 4;
    return (image.data[i] + 2 * image.data[i + 1] + image.data[i + 2]) / 4;
  };
  function edge(image: PixelImage, x: number, y: number) {
    const dx = luminance(image, x + step, y) - luminance(image, x - step, y);
    const dy = luminance(image, x, y + step) - luminance(image, x, y - step);
    const scale = Math.max(8, Math.hypot(dx, dy));
    return [dx / scale, dy / scale];
  }
  const features: { x: number; y: number; dx: number; dy: number }[] = [];
  for (let y = 5 * step; y < lit.height - 5 * step; y += 2 * step) {
    for (let x = 5 * step; x < lit.width - 5 * step; x += 2 * step) {
      const [dx, dy] = edge(lit, x, y);
      if (Math.hypot(dx, dy) > 0.8) features.push({ x, y, dx, dy });
    }
  }
  if (features.length < 20) return null;
  function score(dx: number, dy: number) {
    let sum = 0;
    for (const p of features) {
      const [rx, ry] = edge(base, p.x + dx, p.y + dy);
      sum += rx * p.dx + ry * p.dy;
    }
    return sum / features.length;
  }
  let best = { x: 0, y: 0, score: score(0, 0) };
  for (let y = -3; y <= 3; y++) {
    for (let x = -3; x <= 3; x++) {
      const similarity = score(x * step, y * step);
      if (similarity > best.score + 0.001)
        best = { x: x * step, y: y * step, score: similarity };
    }
  }
  // A best match on the search boundary might be larger than the supported motion.
  if (
    best.score < 0.62 ||
    Math.max(Math.abs(best.x), Math.abs(best.y)) >= 3 * step
  )
    return null;
  const coarse = best;
  for (let y = coarse.y - step + 1; y < coarse.y + step; y++) {
    for (let x = coarse.x - step + 1; x < coarse.x + step; x++) {
      const similarity = score(x, y);
      if (similarity > best.score + 0.001) best = { x, y, score: similarity };
    }
  }
  return { x: best.x, y: best.y };
}

function patchAt(image: PixelImage, x: number, y: number, radius: number) {
  const samples: number[][] = [];
  for (const dy of [-radius, 0, radius]) {
    for (const dx of [-radius, 0, radius])
      samples.push(pixel(image, x + dx, y + dy));
  }
  const values = [0, 1, 2].map((c) => median(samples.map((p) => p[c])));
  // Skip boundaries, specular peaks and clipped dark channels.
  if (
    values.some((v) => v <= 2 || v >= 253) ||
    samples.some((p) => p.some((v, c) => Math.abs(v - values[c]) > 15))
  )
    return null;
  return values;
}

export function preparePair(lit: PixelImage, base: PixelImage) {
  const patches: Patch[] = [];
  const aligned =
    lit.width === base.width &&
    lit.height === base.height &&
    matchFrames(lit, base);
  if (!aligned)
    return { patches, offset: null, width: lit.width, height: lit.height };
  const radius = Math.max(1, Math.round(Math.min(lit.width, lit.height) / 200));
  const gap = Math.max(
    radius * 3,
    Math.round(Math.min(lit.width, lit.height) / 22),
  );
  const margin = radius + Math.max(Math.abs(aligned.x), Math.abs(aligned.y));
  for (let y = margin + gap / 2; y < lit.height - margin; y += gap) {
    for (let x = margin + gap / 2; x < lit.width - margin; x += gap) {
      const px = Math.floor(x),
        py = Math.floor(y);
      const a = patchAt(lit, px, py, radius);
      const b = patchAt(base, px + aligned.x, py + aligned.y, radius);
      if (a && b) patches.push({ x: px, y: py, lit: a, base: b });
    }
  }
  return { patches, offset: aligned, width: lit.width, height: lit.height };
}

function distance(a: number[], b: number[]) {
  return Math.hypot(...a.map((v, i) => v - b[i]));
}

// Solve the centred 3-channel ridge regression, with a free intercept and identity prior.
function affine(patches: Patch[], target: number[]) {
  const mean = (side: "base" | "lit") =>
    [0, 1, 2].map(
      (c) => patches.reduce((sum, p) => sum + p[side][c], 0) / patches.length,
    );
  const xMean = mean("lit"),
    yMean = mean("base");
  const matrix = Array.from({ length: 3 }, () => Array<number>(6).fill(0));
  for (const p of patches) {
    for (let i = 0; i < 3; i++) {
      const x = p.lit[i] - xMean[i];
      for (let j = 0; j < 3; j++) {
        matrix[i][j] += x * (p.lit[j] - xMean[j]);
        matrix[i][3 + j] += x * (p.base[j] - yMean[j]);
      }
    }
  }
  // Require three independent colour directions before fitting cross-channel terms.
  // Positive leading minors of XᵀX − εI bound the smallest singular value from below.
  const floor = (0.05 * 255) ** 2;
  const a = matrix[0][0] - floor,
    b = matrix[1][1] - floor,
    c = matrix[2][2] - floor;
  const xy = matrix[0][1],
    xz = matrix[0][2],
    yz = matrix[1][2];
  const minor = a * b - xy * xy;
  if (
    a <= 0 ||
    minor <= 0 ||
    minor * c + 2 * xy * xz * yz - a * yz * yz - b * xz * xz <= 0
  )
    return null;
  for (let i = 0; i < 3; i++) {
    matrix[i][i] += 0.01 * 255 ** 2;
    matrix[i][3 + i] += 0.01 * 255 ** 2;
  }
  for (let c = 0; c < 3; c++) {
    let pivot = c;
    for (let i = c + 1; i < 3; i++)
      if (Math.abs(matrix[i][c]) > Math.abs(matrix[pivot][c])) pivot = i;
    [matrix[c], matrix[pivot]] = [matrix[pivot], matrix[c]];
    const scale = matrix[c][c];
    matrix[c] = matrix[c].map((v) => v / scale);
    for (let i = 0; i < 3; i++) {
      if (i === c) continue;
      const factor = matrix[i][c];
      matrix[i] = matrix[i].map((v, j) => v - factor * matrix[c][j]);
    }
  }
  return yMean.map(
    (v, c) =>
      v +
      target.reduce((sum, t, j) => sum + (t - xMean[j]) * matrix[j][3 + c], 0),
  );
}

export function correctPair(
  pair: PhotoPair,
  rect: Rect,
  raw: RGB,
): { rgb?: RGB; message: string } {
  if (!pair.offset)
    return {
      message:
        "The frames could not be aligned. Use the same framing for both photos.",
    };
  const target = channels(raw);
  if (target.some((v) => v <= 2 || v >= 253))
    return { message: "The selection contains a clipped color channel." };
  const cx = rect.x + rect.width / 2,
    cy = rect.y + rect.height / 2;
  const margin = Math.max(3, Math.min(pair.width, pair.height) * 0.045);
  const nearby = pair.patches
    .filter(
      (p) =>
        Math.abs(p.x - cx) > rect.width / 2 + margin ||
        Math.abs(p.y - cy) > rect.height / 2 + margin,
    )
    .sort(
      (a, b) => Math.hypot(a.x - cx, a.y - cy) - Math.hypot(b.x - cx, b.y - cy),
    );
  // Repeated pixels from a single flat surface must not outvote independent colours.
  const anchors: Patch[] = [];
  for (const p of nearby) {
    if (anchors.every((a) => distance(a.lit, p.lit) >= 7)) anchors.push(p);
    if (anchors.length === 48) break;
  }
  if (anchors.length < 8)
    return {
      message: "Too few distinct surrounding colors match across the pair.",
    };
  const closest = [...anchors]
    .sort((a, b) => distance(a.lit, target) - distance(b.lit, target))
    .slice(0, 8);
  const shadow = Math.min(1, Math.max(0, (112 - Math.max(...target)) / 48));
  const gains = target.map((_, c) =>
    median(closest.map((p) => p.base[c] / p.lit[c])),
  );
  if (
    shadow > 0 &&
    closest.filter((p) =>
      p.lit.some((v, c) => Math.abs(Math.log2(p.base[c] / v / gains[c])) > 0.6),
    ).length >= 4
  ) {
    return { message: "Nearby surfaces disagree about the lighting change." };
  }
  const global = shadow === 1 ? target : affine(anchors, target);
  if (!global)
    return {
      message:
        "The surrounding colors do not span enough hues for this estimate.",
    };
  const values = global.map((v, c) =>
    Math.round((1 - shadow) * v + shadow * target[c] * gains[c]),
  );
  if (values.some((v) => v < 0 || v > 255))
    return { message: "The estimated color is outside the display range." };
  const [r, g, b] = values;
  return {
    rgb: { r, g, b },
    message: "Estimated appearance under the reference lighting.",
  };
}
