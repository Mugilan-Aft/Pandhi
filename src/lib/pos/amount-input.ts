import { rupeesToPaise } from "@/lib/money/rupees";

/**
 * One amount reducer for the checkout, shared by the on-screen keypad and
 * the physical keyboard or numpad. The amount stays a string while typed
 * and becomes integer paise only by string parsing (never floats). The
 * server works out change and remainders.
 */

export const MAX_WHOLE_DIGITS = 7;

export type AmountKey =
  | "0"
  | "1"
  | "2"
  | "3"
  | "4"
  | "5"
  | "6"
  | "7"
  | "8"
  | "9"
  | "."
  | "backspace"
  | "clear";

export function applyAmountKey(current: string, key: string): string {
  if (key === "clear") {
    return "";
  }
  if (key === "backspace") {
    return current.slice(0, -1);
  }
  if (key === ".") {
    if (current.includes(".")) {
      return current;
    }
    return current === "" ? "0." : `${current}.`;
  }
  if (!/^[0-9]$/.test(key)) {
    return current;
  }
  const point = current.indexOf(".");
  if (point >= 0) {
    return current.length - point - 1 >= 2 ? current : `${current}${key}`;
  }
  if (current === "0") {
    return key;
  }
  return current.length >= MAX_WHOLE_DIGITS ? current : `${current}${key}`;
}

/** Integer paise for a typed amount, or null when empty or invalid. */
export function amountToPaise(text: string): number | null {
  const trimmed = text.endsWith(".") ? text.slice(0, -1) : text;
  return trimmed === "" ? null : rupeesToPaise(trimmed);
}

/** The amount key a keydown means, from the top row or the numpad. */
export function amountKeyFromEvent(event: {
  key: string;
  code: string;
}): AmountKey | null {
  if (/^[0-9]$/.test(event.key)) {
    return event.key as AmountKey;
  }
  if (
    event.key === "." ||
    event.key === "Decimal" ||
    (event.code === "NumpadDecimal" && event.key === ",")
  ) {
    return ".";
  }
  if (event.key === "Backspace") {
    return "backspace";
  }
  if (event.key === "Delete") {
    return "clear";
  }
  return null;
}

/**
 * A numpad digit or point pressed with Num Lock off arrives as a
 * navigation key (End, ArrowDown, Clear, Delete...) instead of a digit.
 * Judged from the key itself, which is what the browser really received.
 */
export function isNumpadWithNumLockOff(event: {
  code: string;
  key: string;
}): boolean {
  if (/^Numpad[0-9]$/.test(event.code)) {
    return !/^[0-9]$/.test(event.key);
  }
  if (event.code === "NumpadDecimal") {
    return ![".", ",", "Decimal"].includes(event.key);
  }
  return false;
}
