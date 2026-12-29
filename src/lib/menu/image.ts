export const MENU_IMAGE_MIME_TYPES = [
  "image/jpeg",
  "image/png",
  "image/webp",
] as const;

export const MENU_IMAGE_MAX_BYTES = 2_097_152;

export function menuImageError(file: {
  type: string;
  size: number;
}): string | null {
  if (
    !MENU_IMAGE_MIME_TYPES.includes(
      file.type as (typeof MENU_IMAGE_MIME_TYPES)[number],
    )
  ) {
    return "Use a JPEG, PNG, or WebP image.";
  }
  if (file.size > MENU_IMAGE_MAX_BYTES) {
    return "Image must be 2 MB or smaller.";
  }
  return null;
}
