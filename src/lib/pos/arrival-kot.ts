/**
 * Which kitchen slips to print when a QR AC order arrives, and which to
 * print again at settlement. Dedupes by kots.printed_at (set after a
 * successful till print).
 */

export type ArrivalKotCandidate = {
  kotId: string;
  source?: "customer_qr" | "counter" | "captain";
  printedAt?: string | null;
};

/** Unprinted QR tickets — the till prints these on arrival. */
export function slipsForArrivalPrint<T extends ArrivalKotCandidate>(
  slips: readonly T[],
): T[] {
  return slips.filter(
    (slip) => slip.source === "customer_qr" && !slip.printedAt,
  );
}

/**
 * Settlement prints only tickets that never made it onto paper at arrival
 * (printer off, till closed, etc.). Already-printed QR tickets are skipped.
 */
export function slipsForSettlementPrint<T extends ArrivalKotCandidate>(
  slips: readonly T[],
): T[] {
  return slips.filter((slip) => !slip.printedAt);
}
