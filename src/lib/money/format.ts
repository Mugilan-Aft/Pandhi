/** Digit form of one server amount, for an input that will be sent back as paise. */
export function paiseInput(paise: number): string {
  const absolute = Math.abs(paise);
  const whole = Math.trunc(absolute / 100);
  const fraction = absolute % 100;
  return `${whole}.${fraction.toString().padStart(2, "0")}`;
}

const inr = new Intl.NumberFormat("en-IN", {
  style: "currency",
  currency: "INR",
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});

/**
 * Show one server amount in rupees. The paise integer is split for display;
 * tax, discounts, and totals stay in Postgres.
 */
export function formatRupees(paise: number): string {
  const negative = paise < 0;
  const absolute = Math.abs(Math.trunc(paise));
  const whole = Math.trunc(absolute / 100);
  const fraction = (absolute % 100).toString().padStart(2, "0");
  const probe = negative ? (whole === 0 ? -1 : -whole) : whole;
  return inr
    .formatToParts(probe)
    .map((part) => {
      if (part.type === "fraction") {
        return fraction;
      }
      if (part.type === "integer" && negative && whole === 0) {
        return "0";
      }
      return part.value;
    })
    .join("");
}

/** Show one server amount. Totals are never added here. */
export function formatPaise(paise: number): string {
  const negative = paise < 0;
  const absolute = Math.abs(paise);
  const whole = Math.trunc(absolute / 100);
  const fraction = absolute % 100;
  return `${negative ? "-" : ""}₹${whole}.${fraction.toString().padStart(2, "0")}`;
}
