import { expect, test } from "@playwright/test";

test("saved photos produce the same corrected reading offline, and replacing the pair clears it", async ({
  page,
  context,
}) => {
  await page.goto("./#color");
  await page.evaluate(() => navigator.serviceWorker.ready.then(() => true));
  await expect
    .poll(() => page.evaluate(() => !!navigator.serviceWorker.controller))
    .toBe(true);
  await context.setOffline(true);
  const frames = await page.evaluate(() =>
    [false, true].map((lit) => {
      const canvas = document.createElement("canvas");
      canvas.width = 360;
      canvas.height = 240;
      const ctx = canvas.getContext("2d")!;
      const paint = (
        x: number,
        y: number,
        w: number,
        h: number,
        rgb: number[],
      ) => {
        const v = rgb.map((c, i) =>
          Math.round(c * (lit ? [1.4, 1.2, 1.1][i] : 1)),
        );
        ctx.fillStyle = "rgb(" + v.join(",") + ")";
        ctx.fillRect(x, y, w, h);
      };
      for (let y = 0; y < 6; y++)
        for (let x = 0; x < 9; x++) {
          const n = x + y * 9;
          paint(x * 40, y * 40, 40, 40, [
            17 + ((n * 31) % 116),
            18 + ((n * 9) % 85),
            19 + ((n * 23) % 107),
          ]);
        }
      paint(125, 75, 110, 90, [40, 35, 30]);
      return canvas.toDataURL("image/png").split(",")[1];
    }),
  );
  const file = (index: number) => ({
    name: index ? "lit.png" : "reference.png",
    mimeType: "image/png",
    buffer: Buffer.from(frames[index], "base64"),
  });
  await page.getByRole("button", { name: "Use a photo pair" }).click();
  await page.getByLabel("Reference photo · light off").setInputFiles(file(0));
  await page.getByLabel("Measurement photo · light on").setInputFiles(file(1));
  await page.getByRole("button", { name: "Analyze photo pair" }).click();
  await expect(
    page.getByText("REFERENCE-LIGHT ESTIMATE", { exact: true }),
  ).toBeVisible();
  await expect(page.getByTestId("pair-raw")).toHaveText("#382A21");
  await expect(page.getByTestId("pair-reference")).toHaveText("#28231E");
  const hex = (await page.getByTestId("color-hex").innerText()).slice(1);
  for (const [i, v] of [40, 35, 30].entries())
    expect(
      Math.abs(parseInt(hex.slice(i * 2, i * 2 + 2), 16) - v),
    ).toBeLessThanOrEqual(2);
  await page.getByLabel("Upload image", { exact: true }).setInputFiles(file(1));
  await expect(page.getByTestId("pair-raw")).toHaveCount(0);
  await expect(page.getByTestId("color-hex")).toHaveText("#382A21");
});

test("pair capture uses confirmed off/on frames and releases the camera", async ({
  page,
}) => {
  await page.goto("./#color");
  await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = 360;
    canvas.height = 240;
    const ctx = canvas.getContext("2d")!;
    let lit = false;
    function paint() {
      ctx.fillStyle = lit ? "#534332" : "#30302E";
      ctx.fillRect(0, 0, 360, 240);
    }
    paint();
    const timer = setInterval(paint, 35);
    const stream = canvas.captureStream(24);
    const track = stream.getVideoTracks()[0];
    const settings = track.getSettings.bind(track);
    track.getCapabilities = () =>
      ({ torch: [false, true] }) as MediaTrackCapabilities;
    track.getSettings = () => ({ ...settings(), torch: lit });
    track.applyConstraints = async (request) => {
      lit = (request?.advanced?.[0] as { torch: boolean }).torch;
      document.body.dataset.torch = String(lit);
      if (lit) document.body.dataset.torchFired = "yes";
      paint();
    };
    const stop = track.stop.bind(track);
    track.stop = () => {
      clearInterval(timer);
      stop();
      document.body.dataset.stopped = "yes";
    };
    Object.defineProperty(navigator.mediaDevices, "getUserMedia", {
      value: async () => stream,
    });
  });
  await page.getByRole("button", { name: "Use a photo pair" }).click();
  await page.getByRole("button", { name: "Open pair camera" }).click();
  await expect(page.locator("body")).toHaveAttribute("data-torch", "false");
  await page.getByRole("button", { name: "Capture off / on pair" }).click();
  await expect(page.locator("body")).toHaveAttribute("data-torch-fired", "yes");
  await expect(page.locator("body")).toHaveAttribute("data-torch", "false");
  await expect(page.locator("body")).toHaveAttribute("data-stopped", "yes");
  await expect(
    page.getByText("UNCORRECTED LIGHT-ON COLOR", { exact: true }),
  ).toBeVisible();
  await expect(page.getByText(/frames could not be aligned/)).toBeVisible();
});
