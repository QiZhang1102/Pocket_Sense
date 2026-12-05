export interface PairFrame {
  canvas: HTMLCanvasElement;
  width: number;
  height: number;
}

export function frame(
  source: CanvasImageSource,
  width: number,
  height: number,
): PairFrame {
  if (!width || !height)
    throw new Error("The camera or photo has no readable frame.");
  const scale = Math.min(1, 1280 / Math.max(width, height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(width * scale));
  canvas.height = Math.max(1, Math.round(height * scale));
  const ctx = canvas.getContext("2d", { willReadFrequently: true })!;
  ctx.fillStyle = "white";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
  return { canvas, width, height };
}

export async function readPhoto(file: File) {
  if (
    !["image/jpeg", "image/png", "image/webp"].includes(file.type) &&
    !(file.type === "" && /\.(jpe?g|png|webp)$/i.test(file.name))
  ) {
    throw new Error("Choose a JPG, PNG, or WebP photo.");
  }
  if (file.size > 40 * 1024 * 1024)
    throw new Error("Choose photos smaller than 40 MB.");
  const url = URL.createObjectURL(file);
  try {
    const image = new Image();
    image.src = url;
    await image.decode();
    return frame(image, image.naturalWidth, image.naturalHeight);
  } finally {
    URL.revokeObjectURL(url);
  }
}
