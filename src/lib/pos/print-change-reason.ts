/**
 * Why a bill changed after it was printed. No manager is asked, so the reason
 * goes to the server, which needs at least three letters, writes it to the
 * audit log and counts it for the cashier in Exceptions.
 */
export const PRINT_CHANGE_OTHER = "other";

export const printChangeReasons = [
  { value: "Guest added items", label: "Guest added items" },
  { value: "Guest cancelled an item", label: "Guest cancelled an item" },
  { value: "Wrong item or quantity", label: "Wrong item or quantity" },
  { value: PRINT_CHANGE_OTHER, label: "Other" },
] as const;

/** True for at least three letters, in any language. */
export function isWrittenReason(text: string): boolean {
  const letters = text.replace(/[\s\p{P}\p{S}\p{N}]/gu, "");
  return Array.from(letters).length >= 3;
}

/** The reason to send, or null while none is chosen or written. */
export function printChangeReasonText(
  choice: string | null,
  other: string,
): string | null {
  if (choice === PRINT_CHANGE_OTHER) {
    return isWrittenReason(other) ? other.trim().slice(0, 200) : null;
  }
  return printChangeReasons.some((reason) => reason.value === choice)
    ? choice
    : null;
}
