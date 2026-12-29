// Every icon of the POS app, made from assets/logo/logo-mark.png.
//
//   node scripts/generate-icons.mjs
//   pnpm tauri icon src-tauri/icons/app-icon-1024.png   (Windows icons)
//
// The mark has soft, half-transparent edges, so each icon is painted on solid
// blue: Windows and phones need icons without see-through pixels.
import { createCanvas, loadImage } from "@napi-rs/canvas";
import { mkdirSync, writeFileSync } from "node:fs";

const BLUE = "#67C6FE";
const SOURCE = "assets/logo/logo-mark.png";

/** The part of the picture that is not empty. */
function markBox(image) {
  const canvas = createCanvas(image.width, image.height);
  const context = canvas.getContext("2d");
  context.drawImage(image, 0, 0);
  const { data } = context.getImageData(0, 0, image.width, image.height);
  let [left, top, right, bottom] = [image.width, image.height, 0, 0];
  for (let y = 0; y < image.height; y += 1) {
    for (let x = 0; x < image.width; x += 1) {
      if (data[(y * image.width + x) * 4 + 3] > 16) {
        left = Math.min(left, x);
        right = Math.max(right, x);
        top = Math.min(top, y);
        bottom = Math.max(bottom, y);
      }
    }
  }
  return { x: left, y: top, width: right - left + 1, height: bottom - top + 1 };
}

/**
 * One square icon. `fill` is how much of the width the mark takes. It is
 * drawn large and halved step by step, which keeps small sizes sharp.
 */
function icon(image, box, size, fill) {
  let side = size;
  while (side < 1024) {
    side *= 2;
  }
  let canvas = createCanvas(side, side);
  let context = canvas.getContext("2d");
  context.fillStyle = BLUE;
  context.fillRect(0, 0, side, side);
  const scale = (side * fill) / Math.max(box.width, box.height);
  const [width, height] = [box.width * scale, box.height * scale];
  context.imageSmoothingQuality = "high";
  context.drawImage(
    image,
    box.x,
    box.y,
    box.width,
    box.height,
    (side - width) / 2,
    (side - height) / 2,
    width,
    height,
  );
  while (side > size) {
    side /= 2;
    const half = createCanvas(side, side);
    context = half.getContext("2d");
    context.imageSmoothingQuality = "high";
    context.drawImage(canvas, 0, 0, side, side);
    canvas = half;
  }
  return canvas;
}

/** A .ico file that holds PNG pictures, as every current browser reads. */
function ico(pictures) {
  const header = Buffer.alloc(6 + pictures.length * 16);
  header.writeUInt16LE(1, 2);
  header.writeUInt16LE(pictures.length, 4);
  let offset = header.length;
  pictures.forEach(({ size, png }, index) => {
    const at = 6 + index * 16;
    header.writeUInt8(size, at);
    header.writeUInt8(size, at + 1);
    header.writeUInt16LE(1, at + 4);
    header.writeUInt16LE(32, at + 6);
    header.writeUInt32LE(png.length, at + 8);
    header.writeUInt32LE(offset, at + 12);
    offset += png.length;
  });
  return Buffer.concat([header, ...pictures.map(({ png }) => png)]);
}

const image = await loadImage(SOURCE);
const box = markBox(image);
const png = (size, fill) => icon(image, box, size, fill).toBuffer("image/png");

mkdirSync("public/icons", { recursive: true });
const FILL = 0.8;
const files = {
  "public/icons/icon-192.png": png(192, FILL),
  "public/icons/icon-512.png": png(512, FILL),
  // Android cuts this one to a circle: the mark stays well inside it.
  "public/icons/icon-maskable-512.png": png(512, 0.56),
  "public/icons/apple-touch-icon.png": png(180, FILL),
  "public/favicon.ico": ico(
    [16, 32, 48].map((size) => ({ size, png: png(size, 0.88) })),
  ),
  // Shown inside pages, at up to 64 px on a sharp screen.
  "public/icons/pos-logo.png": png(128, FILL),
  "desktop/ui/pos-logo.png": png(128, FILL),
  "qr-menu-web/app/icon.png": png(96, FILL),
  // The source for `pnpm tauri icon`.
  "src-tauri/icons/app-icon-1024.png": png(1024, FILL),
};
for (const [path, bytes] of Object.entries(files)) {
  writeFileSync(path, bytes);
  console.log(path, `${Math.ceil(bytes.length / 1024)} KB`);
}
