/** Print a percent the database already calculated. */
export function formatChangePercent(change: number | null): string {
  if (change === null) {
    return "No comparison";
  }
  if (change > 0) {
    return `+${change}%`;
  }
  return `${change}%`;
}
