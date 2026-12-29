/**
 * Text for a count badge on a header button: nothing at zero, the number up
 * to 9, then "9+" so the badge stays one small circle.
 */
export function countBadgeLabel(count: number): string | null {
  if (!Number.isFinite(count) || count <= 0) {
    return null;
  }
  return count > 9 ? "9+" : String(Math.trunc(count));
}
