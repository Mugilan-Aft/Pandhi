import { formatRupees } from "@/lib/money/format";

function billDateParts(
  iso: string,
  timeZone: string,
): Record<string, string> | null {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) {
    return null;
  }
  return Object.fromEntries(
    new Intl.DateTimeFormat("en-GB", {
      timeZone,
      day: "2-digit",
      month: "2-digit",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h12",
    })
      .formatToParts(date)
      .map((part) => [part.type, part.value]),
  );
}

/** DD/MM/YYYY hh:mm AM/PM in the restaurant's timezone. */
export function formatBillDateTime(iso: string, timeZone: string): string {
  const parts = billDateParts(iso, timeZone);
  if (!parts) {
    return "";
  }
  const period = (parts.dayPeriod ?? "").toUpperCase();
  return `${parts.day}/${parts.month}/${parts.year} ${parts.hour}:${parts.minute} ${period}`.trim();
}

/** DD/MM/YY for the compact bill header. */
export function formatBillDateShort(iso: string, timeZone: string): string {
  const parts = billDateParts(iso, timeZone);
  if (!parts?.year) {
    return "";
  }
  return `${parts.day}/${parts.month}/${parts.year.slice(-2)}`;
}

/** hh:mm AM/PM for the compact bill header. */
export function formatBillTime(iso: string, timeZone: string): string {
  const parts = billDateParts(iso, timeZone);
  if (!parts) {
    return "";
  }
  const period = (parts.dayPeriod ?? "").toUpperCase();
  return `${parts.hour}:${parts.minute} ${period}`.trim();
}

/** Trailing sequence from bill_no (TC/2026-27/000027 → 27) as Token No. */
export function billTokenNo(billNo: string): string {
  const segment = billNo.split("/").pop()?.trim() ?? billNo.trim();
  const stripped = segment.replace(/^0+/, "");
  return stripped.length > 0 ? stripped : "0";
}

/** A server amount for a table column: digits only, no rupee sign. */
export function formatColumnAmount(paise: number): string {
  return formatRupees(paise).replace("₹", "");
}

/** A rate in basis points as a percentage, such as 250 -> "2.5%". */
export function formatRateBp(rateBp: number): string {
  return `${Number((rateBp / 100).toFixed(2))}%`;
}

/**
 * The GST rate the bill can state for CGST, SGST, or IGST. A bill whose taxed
 * items share one rate names it; mixed rates are printed without one.
 */
export function gstRateLabels(itemRatesBp: readonly number[]): {
  cgst: string | null;
  sgst: string | null;
  igst: string | null;
} {
  const rates = [...new Set(itemRatesBp.filter((rate) => rate > 0))];
  if (rates.length !== 1 || rates[0] === undefined) {
    return { cgst: null, sgst: null, igst: null };
  }
  const half = formatRateBp(rates[0] / 2);
  return { cgst: half, sgst: half, igst: formatRateBp(rates[0]) };
}

const methodNames: Record<string, string> = {
  cash: "Cash",
  card: "Card",
  upi: "UPI",
  wallet: "Wallet",
  loyalty: "Points",
  other: "Other",
};

export function paymentMethodName(method: string): string {
  return methodNames[method] ?? method;
}
