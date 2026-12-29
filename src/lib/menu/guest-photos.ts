import { isPublicSite } from "@/lib/floor/public-site";

/**
 * Whether guests can see dish photos. The guest menu (qr-menu-web) is a
 * separate site with its own settings, and a wrong storage address there
 * breaks every photo while the POS looks fine. So the POS asks the guest menu
 * for one table, as a phone does, and compares the address of a photo.
 */
export type GuestPhotoCheck = {
  /** The POS's own storage address, or null when it is unusable. */
  storageBase: string | null;
  menuSite: string | undefined;
  table: { name: string; token: string } | null;
  /** The id of an item that has an uploaded photo. */
  itemWithPhoto: string | null;
};

/** What to fix, or null when photos are fine or it cannot tell. */
export async function guestPhotoProblem(
  { storageBase, menuSite, table, itemWithPhoto }: GuestPhotoCheck,
  fetchFn: typeof fetch = fetch,
): Promise<string | null> {
  if (!storageBase) {
    return "NEXT_PUBLIC_SUPABASE_URL is missing or is not a full https:// address in the POS settings.";
  }
  if (!menuSite || !isPublicSite(menuSite) || !table || !itemWithPhoto) {
    return null;
  }
  const url = new URL("/api/public/menu", menuSite);
  url.search = new URLSearchParams({
    table: table.name,
    token: table.token,
  }).toString();
  let imageUrl: unknown;
  try {
    const response = await fetchFn(url, {
      cache: "no-store",
      signal: AbortSignal.timeout(8_000),
    });
    const body = (await response.json()) as {
      items?: { id?: unknown; imageUrl?: unknown }[];
    };
    const item = response.ok
      ? body.items?.find((entry) => entry.id === itemWithPhoto)
      : undefined;
    if (!item) {
      return null;
    }
    imageUrl = item.imageUrl;
  } catch {
    return null;
  }
  return typeof imageUrl === "string" &&
    imageUrl.startsWith(`${storageBase}/menu/`)
    ? null
    : `The guest menu site uses the wrong storage address. In its hosting settings, set NEXT_PUBLIC_SUPABASE_URL / storage base to ${storageBase} and deploy it again.`;
}
