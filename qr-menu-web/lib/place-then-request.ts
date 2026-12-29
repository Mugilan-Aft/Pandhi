/**
 * Combined "Place order & Request bill" sequencing for the guest cart.
 * Step 2 runs only when step 1 succeeds; a failed bill request does not
 * roll back the order.
 */
export type PlaceThenRequestResult =
  | { status: "place_failed" }
  | { status: "request_failed" }
  | { status: "ok" };

export async function placeThenRequestBill(actions: {
  place: () => Promise<boolean>;
  requestBill: () => Promise<boolean>;
}): Promise<PlaceThenRequestResult> {
  const placed = await actions.place();
  if (!placed) {
    return { status: "place_failed" };
  }
  const requested = await actions.requestBill();
  if (!requested) {
    return { status: "request_failed" };
  }
  return { status: "ok" };
}
