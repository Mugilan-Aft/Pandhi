/** A bill line quantity. Matches posLineSchema (1–999). */
export const MAX_LINE_QTY = 999;

/**
 * A typed quantity. Empty or zero is not a quantity (the minus button
 * removes a line; typing does not). Anything above the maximum clamps.
 */
export function parseLineQty(raw: string): number | null {
  const digits = raw.replace(/\D/g, "");
  if (digits === "") {
    return null;
  }
  const next = Number(digits);
  if (!Number.isInteger(next) || next < 1) {
    return null;
  }
  return Math.min(MAX_LINE_QTY, next);
}
