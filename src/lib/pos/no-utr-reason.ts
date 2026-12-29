/**
 * Why a UPI payment was taken without the last 4 digits of the UTR. The
 * chosen reason goes to the server, which flags the payment "confirmed
 * without UTR" and writes it to the audit log.
 */
export const NO_UTR_OTHER = "other";

export const noUtrReasons = [
  {
    value: "Payment seen on the customer's phone",
    label: "Guest's phone",
  },
  { value: "Soundbox announced the payment", label: "Soundbox" },
  { value: "Merchant app is slow", label: "App is slow" },
  { value: NO_UTR_OTHER, label: "Other" },
] as const;

/** The first listed reason: the most common case, so checkout stays one step. */
export const DEFAULT_NO_UTR_REASON: string = noUtrReasons[0].value;

/** The reason text to send, or null when "Other" has no words yet. */
export function noUtrReasonText(choice: string, other: string): string | null {
  if (choice === NO_UTR_OTHER) {
    const text = other.trim();
    return text.length > 0 ? text.slice(0, 200) : null;
  }
  return noUtrReasons.some((reason) => reason.value === choice) ? choice : null;
}
