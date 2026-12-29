import { MENU_IMAGE_MAX_BYTES } from "@/lib/menu/image";

/**
 * Makes a phone photo small enough for a guest's phone before it is
 * uploaded: longest side 1200 px, aiming for under 200 KB.
 */

export const PHOTO_MAX_SIDE = 1200;
export const PHOTO_TARGET_BYTES = 200 * 1024;
/** The file the owner may pick. It is shrunk before upload. */
export const PHOTO_SOURCE_MAX_BYTES = 20 * 1024 * 1024;

/** The size to draw at: never larger than the original. */
export function fitWithin(
  width: number,
  height: number,
  max = PHOTO_MAX_SIDE,
): { width: number; height: number } {
  const scale = Math.min(1, max / Math.max(width, height));
  return {
    width: Math.max(1, Math.round(width * scale)),
    height: Math.max(1, Math.round(height * scale)),
  };
}

export type Encode = (
  side: number,
  type: string,
  quality: number,
) => Promise<Blob | null>;

/**
 * The first encoding under the target, else the smallest one found that the
 * server accepts. Some browsers cannot write WebP and return PNG instead;
 * JPEG is used then.
 */
export async function chooseEncoding(encode: Encode): Promise<Blob | null> {
  let smallest: Blob | null = null;
  for (const type of ["image/webp", "image/jpeg"]) {
    for (const [side, quality] of [
      [1200, 0.82],
      [1200, 0.7],
      [1200, 0.58],
      [900, 0.6],
    ] as const) {
      const blob = await encode(side, type, quality);
      if (!blob || blob.type !== type) {
        break;
      }
      if (blob.size <= PHOTO_TARGET_BYTES) {
        return blob;
      }
      if (!smallest || blob.size < smallest.size) {
        smallest = blob;
      }
    }
  }
  return smallest && smallest.size <= MENU_IMAGE_MAX_BYTES ? smallest : null;
}

export async function preparePhoto(
  file: File,
): Promise<{ file: File; error: null } | { file: null; error: string }> {
  const unreadable = {
    file: null,
    error: "This photo could not be read. Choose a JPEG, PNG or WebP.",
  } as const;
  let bitmap: ImageBitmap;
  try {
    // from-image: keeps photos taken sideways on a phone the right way up.
    bitmap = await createImageBitmap(file, { imageOrientation: "from-image" });
  } catch {
    return unreadable;
  }
  try {
    const blob = await chooseEncoding((side, type, quality) => {
      const size = fitWithin(bitmap.width, bitmap.height, side);
      const canvas = document.createElement("canvas");
      canvas.width = size.width;
      canvas.height = size.height;
      const context = canvas.getContext("2d");
      if (!context) {
        return Promise.resolve(null);
      }
      // Photos have no transparency to keep, and JPEG would turn it black.
      context.fillStyle = "white";
      context.fillRect(0, 0, size.width, size.height);
      context.drawImage(bitmap, 0, 0, size.width, size.height);
      return new Promise((resolve) => canvas.toBlob(resolve, type, quality));
    });
    if (!blob) {
      return unreadable;
    }
    const extension = blob.type === "image/webp" ? "webp" : "jpg";
    return {
      file: new File([blob], `photo.${extension}`, { type: blob.type }),
      error: null,
    };
  } finally {
    bitmap.close();
  }
}
