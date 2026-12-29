/**
 * Whether an order prints kitchen slips. No order is taken by hand: takeaway,
 * AC and Non-AC orders all print a KOT, from a QR or from the counter.
 * Delivery and aggregator orders print none.
 *
 * Caller must also honour the restaurant printCounterKot master switch.
 */
export function printsKot(input: { orderType: string }): boolean {
  return input.orderType === "takeaway" || input.orderType === "dine_in";
}
