import { normalizeIndianMobile } from "@/lib/customers/schema";

/**
 * The customer fields in the checkout popup: "Customer name" and
 * "Customer phone". Both are optional. A customer is never created while
 * typing; a new one is saved only when the payment completes.
 */

export type ChosenCustomer = {
  name: string;
  phone: string | null;
  tierName: string | null;
  points: number;
};

export type CustomerFieldKind =
  "none" | "existing" | "new" | "name_only" | "invalid";

export function customerFieldState(input: {
  name: string;
  phone: string;
  selected: ChosenCustomer | null;
  /** How many saved customers match what was typed. */
  matches: number;
}): { kind: CustomerFieldKind; message: string | null; canComplete: boolean } {
  if (input.selected) {
    return {
      kind: "existing",
      message: `${input.selected.tierName ?? "No tier"} · ${input.selected.points.toLocaleString("en-IN")} pts`,
      canComplete: true,
    };
  }
  const phone = input.phone.trim();
  const name = input.name.trim();
  if (phone.length > 0) {
    if (
      !normalizeIndianMobile(phone) ||
      phone.replace(/\D/g, "").length !== 10
    ) {
      return {
        kind: "invalid",
        message: "Enter a 10-digit mobile number, or clear the phone",
        canComplete: false,
      };
    }
    return {
      kind: "new",
      message:
        input.matches > 0
          ? "Pick a match below, or this number is saved as a new customer"
          : "New customer will be saved with this bill",
      canComplete: true,
    };
  }
  if (name.length > 0) {
    return {
      kind: "name_only",
      message: "Add a phone number to save this customer",
      canComplete: true,
    };
  }
  return { kind: "none", message: null, canComplete: true };
}

/** Digits only, at most 10. */
export function cleanPhoneInput(value: string): string {
  return value.replace(/\D/g, "").slice(0, 10);
}

/** What to search saved customers by: phone from 3 digits, else name. */
export function customerSearchQuery(
  name: string,
  phone: string,
): string | null {
  const digits = cleanPhoneInput(phone);
  if (digits.length >= 3) {
    return digits;
  }
  const trimmed = name.trim();
  return trimmed.length >= 2 ? trimmed : null;
}
