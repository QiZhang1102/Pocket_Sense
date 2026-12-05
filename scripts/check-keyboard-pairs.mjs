// Offline evaluation of the two MIT desk views. See docs/PAIRED_COLOR.md for data layout.
import { readFile, readdir } from "node:fs/promises";
import path from "node:path";
import { chromium } from "playwright";
import { createServer } from "vite";

const root = process.argv[2];
if (!root)
  throw new Error("Pass the directory containing the extracted MIT scenes.");
const site = await createServer({
  server: { host: "127.0.0.1", port: 0 },
  logLevel: "error",
});
let browser;
try {
  await site.listen();
  browser = await chromium.launch();
  const page = await browser.newPage();
  await page.goto(site.resolvedUrls.local[0]);
  for (const [scene, rect] of [
    ["elm_1floor_study1", { x: 630, y: 569, width: 8, height: 3 }],
    ["elm_1floor_study2", { x: 623, y: 574, width: 8, height: 3 }],
  ]) {
    const image = async (dir) =>
      (await readFile(path.join(root, scene, `dir_${dir}_mip2.jpg`))).toString(
        "base64",
      );
    const reference = await image(9);
    for (let dir = 0; dir < 25; dir++) {
      if (dir === 9) continue;
      const current = await image(dir);
      const result = await evaluatePair(page, reference, current, rect);
      for (const [condition, row] of Object.entries(result)) {
        console.log(JSON.stringify({ scene, dir, condition, ...row }));
      }
    }
  }
  const charts = process.argv[3];
  if (charts) {
    for (const entry of await readdir(charts, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      for (let exposure = 1; exposure <= 4; exposure++) {
        const get = async (light) =>
          (
            await readFile(
              path.join(charts, entry.name, `wb1i${light}e${exposure}-jpg.png`),
            )
          ).toString("base64");
        // Middle half of the final (darkest neutral) patch in the registered 390×260 chart.
        const { chart } = await evaluatePair(
          page,
          await get(2),
          await get(1),
          { x: 341, y: 211, width: 32, height: 32 },
          true,
        );
        console.log(
          JSON.stringify({
            scene: entry.name,
            exposure,
            condition: "chart",
            ...chart,
          }),
        );
      }
    }
  }
} finally {
  await browser?.close();
  await site.close();
}

async function evaluatePair(page, reference, current, rect, chart = false) {
  return page.evaluate(
    async ({ reference, current, rect, chart }) => {
      const { readPhoto } = await import("/src/lib/pairFrames.ts");
      const { preparePair, correctPair } = await import(
        "/src/lib/pairedColor.ts"
      );
      const { sampleRegion } = await import("/src/lib/sampling.ts");
      const { rgbToLab, rgbToHex } = await import("/src/lib/color.ts");
      async function decode(text) {
        const bytes = Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
        const frame = await readPhoto(
          new File([bytes], chart ? "chart.png" : "frame.jpg", {
            type: chart ? "image/png" : "image/jpeg",
          }),
        );
        const { canvas } = frame;
        return {
          data: canvas
            .getContext("2d")
            .getImageData(0, 0, canvas.width, canvas.height),
          sx: canvas.width / frame.width,
          sy: canvas.height / frame.height,
        };
      }
      const [base, lit] = await Promise.all([
        decode(reference),
        decode(current),
      ]);
      const roi = {
        x: Math.round(rect.x * lit.sx),
        y: Math.round(rect.y * lit.sy),
        width: Math.round(rect.width * lit.sx),
        height: Math.round(rect.height * lit.sy),
      };
      const truth = sampleRegion(base.data, roi).median;

      const score = (rgb) => {
        const ref = rgbToLab(truth),
          value = rgbToLab(rgb);
        const dl = value.l - ref.l,
          da = value.a - ref.a,
          db = value.b - ref.b;
        return { hex: rgbToHex(rgb), dl, da, db, de76: Math.hypot(dl, da, db) };
      };
      function assess(data) {
        const raw = sampleRegion(data, roi).median;
        const result = correctPair(preparePair(data, base.data), roi, raw);
        return {
          reference: rgbToHex(truth),
          raw: score(raw),
          corrected: result.rgb ? score(result.rgb) : null,
          status: result.message,
        };
      }
      if (chart) return { chart: assess(lit.data) };
      // A declared stress test on real photographic content. The rendering is already
      // processed JPEG, so this simulated warm beam has no radiometric ground truth.
      const sim = new ImageData(base.data.width, base.data.height);
      const decodeSrgb = (u) =>
        u <= 0.04045 ? u / 12.92 : ((u + 0.055) / 1.055) ** 2.4;
      const lut = Array.from({ length: 256 }, (_, n) => decodeSrgb(n / 255));
      const encodeSrgb = (u) =>
        255 * (u <= 0.0031308 ? 12.92 * u : 1.055 * u ** (1 / 2.4) - 0.055);
      const sigma = sim.height * 0.2;
      const cx = roi.x + roi.width / 2,
        cy = roi.y + roi.height / 2;
      for (let y = 0; y < sim.height; y++) {
        for (let x = 0; x < sim.width; x++) {
          const beam = Math.exp(
            -((x - cx) ** 2 + (y - cy) ** 2) / (2 * sigma ** 2),
          );
          const i = (y * sim.width + x) * 4;
          for (let c = 0; c < 3; c++) {
            const value =
              lut[base.data.data[i + c]] +
              beam * [1.5, 0.84, 0.36][c] * lut[lit.data.data[i + c]];
            sim.data[i + c] = encodeSrgb(Math.min(1, value));
          }
          sim.data[i + 3] = 255;
        }
      }
      return { real: assess(lit.data), simulated: assess(sim) };
    },
    { reference, current, rect, chart },
  );
}
