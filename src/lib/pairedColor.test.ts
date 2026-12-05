import { expect, it } from "vitest";
import { correctPair, preparePair, type PhotoPair } from "./pairedColor";

const rect = { x: 48, y: 48, width: 4, height: 4 };
const pair: PhotoPair = {
  offset: { x: 0, y: 0 },
  width: 100,
  height: 100,
  patches: Array.from({ length: 12 }, (_, i) => {
    const lit = [20 + i * 8, 20 + ((3 * i) % 11) * 6, 20 + ((5 * i) % 11) * 4];
    return {
      x: i * 7 + 3,
      y: 10,
      lit,
      base: lit.map((v, c) => v * [0.5, 0.75, 1][c]),
    };
  }),
};

it("uses nearby gains for shadows while preserving a real change in the selected target", () => {
  expect(correctPair(pair, rect, { r: 60, g: 40, b: 20 }).rgb).toEqual({
    r: 30,
    g: 30,
    b: 20,
  });
  expect(correctPair(pair, rect, { r: 40, g: 28, b: 16 }).rgb).toEqual({
    r: 20,
    g: 21,
    b: 16,
  });
});
it("excludes the target and refuses clipped, featureless, or poorly supported pairs", () => {
  const raw = { r: 55, g: 40, b: 28 };
  expect(
    correctPair(pair, { x: 0, y: 0, width: 100, height: 100 }, raw).rgb,
  ).toBeUndefined();
  expect(correctPair(pair, rect, { ...raw, b: 255 }).rgb).toBeUndefined();
  const uniform = {
    width: 64,
    height: 64,
    data: new Uint8ClampedArray(64 * 64 * 4).fill(30),
  };
  expect(preparePair(uniform, uniform).offset).toBeNull();
  expect(
    correctPair({ ...pair, patches: pair.patches.slice(0, 5) }, rect, raw).rgb,
  ).toBeUndefined();
});

it("declines a cross-channel fit trained on grayscale alone", () => {
  const grayscale = pair.patches.map((p, i) => ({
    ...p,
    lit: Array(3).fill(20 + i * 12),
    base: Array(3).fill(25 + i * 12),
  }));
  expect(
    correctPair({ ...pair, patches: grayscale }, rect, {
      r: 160,
      g: 104,
      b: 40,
    }).rgb,
  ).toBeUndefined();
});
