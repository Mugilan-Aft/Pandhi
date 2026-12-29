/**
 * Items have a single price, stored on a hidden variant named "Regular".
 * That name is never shown. Older bills can still carry a real size such
 * as "Large", which stays visible so history reads correctly.
 */
const HIDDEN_VARIANT = "regular";

export function variantLabel(name: string | null | undefined): string {
  const trimmed = (name ?? "").trim();
  return trimmed.toLowerCase() === HIDDEN_VARIANT ? "" : trimmed;
}

/** "Item" or "Item, Size" for a line on screen, a ticket, or a receipt. */
export function itemLabel(
  itemName: string,
  variantName: string | null | undefined,
): string {
  const size = variantLabel(variantName);
  return size ? `${itemName}, ${size}` : itemName;
}
