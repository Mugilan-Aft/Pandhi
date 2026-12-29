const inr = new Intl.NumberFormat("en-IN", {
  style: "currency",
  currency: "INR",
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});

/** Display a server paise amount. This does not add tax. */
export function formatRupees(paise: number): string {
  return inr.format(Math.trunc(paise) / 100);
}
