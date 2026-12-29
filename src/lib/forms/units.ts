import { paiseInput } from "@/lib/money/format";
import { rupeesToPaise } from "@/lib/money/rupees";

/** Round a plain decimal string to a fixed number of places. Invalid text is null. */
export function roundDecimalInput(
  input: string,
  places: number,
): string | null {
  const trimmed = input.trim();
  if (!/^\d+(\.\d+)?$/.test(trimmed)) {
    return null;
  }
  const [whole, fraction = ""] = trimmed.split(".");
  if (fraction.length <= places) {
    return `${whole}.${fraction.padEnd(places, "0")}`;
  }
  const kept = fraction.slice(0, places);
  const next = Number(fraction[places] ?? "0");
  const rounded = Number(kept) + (next >= 5 ? 1 : 0);
  if (String(rounded).length > places) {
    return `${Number(whole) + 1}.${"0".repeat(places)}`;
  }
  return `${whole}.${String(rounded).padStart(places, "0")}`;
}

/** Rupees typed by staff, rounded to 2 decimals, as integer paise. */
export function parseRupees(input: string): number | null {
  const rounded = roundDecimalInput(input, 2);
  if (rounded === null) {
    return null;
  }
  return rupeesToPaise(rounded);
}

/** Stored paise shown in a rupee field. 12000 becomes "120.00". */
export function formatRupeesInput(paise: number): string {
  return paiseInput(paise);
}

/** Percent typed by staff, rounded to 2 decimals, as basis points. 100% is 10000. */
export function parsePercent(input: string): number | null {
  const rounded = roundDecimalInput(input, 2);
  if (rounded === null) {
    return null;
  }
  const [whole, fraction] = rounded.split(".");
  const basis = Number(whole) * 100 + Number(fraction);
  if (basis > 10000) {
    return null;
  }
  return basis;
}

/** Stored basis points shown as a percent. 1800 becomes "18.00". */
export function formatPercent(basisPoints: number): string {
  const whole = Math.trunc(basisPoints / 100);
  const fraction = Math.abs(basisPoints % 100);
  return `${whole}.${fraction.toString().padStart(2, "0")}`;
}

/** HH:MM as minutes from midnight. */
export function parseTime(input: string): number | null {
  const match = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(input.trim());
  if (!match) {
    return null;
  }
  return Number(match[1]) * 60 + Number(match[2]);
}

/** Minutes from midnight shown as HH:MM. */
export function formatTime(minutes: number): string {
  const hours = Math.trunc(minutes / 60);
  const rest = minutes % 60;
  return `${hours.toString().padStart(2, "0")}:${rest.toString().padStart(2, "0")}`;
}
