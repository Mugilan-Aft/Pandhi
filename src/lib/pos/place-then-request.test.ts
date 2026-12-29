import { describe, expect, it, vi } from "vitest";

/**
 * Mirrors qr-menu-web/lib/place-then-request.ts — keep both in sync.
 * The guest site has no vitest runner yet; the sequencing contract lives here.
 */
async function placeThenRequestBill(actions: {
  place: () => Promise<boolean>;
  requestBill: () => Promise<boolean>;
}): Promise<"place_failed" | "request_failed" | "ok"> {
  const placed = await actions.place();
  if (!placed) {
    return "place_failed";
  }
  const requested = await actions.requestBill();
  if (!requested) {
    return "request_failed";
  }
  return "ok";
}

describe("placeThenRequestBill", () => {
  it("does not request the bill when placing fails", async () => {
    const requestBill = vi.fn(async () => true);
    const result = await placeThenRequestBill({
      place: async () => false,
      requestBill,
    });
    expect(result).toBe("place_failed");
    expect(requestBill).not.toHaveBeenCalled();
  });

  it("reports request_failed after a successful place", async () => {
    const result = await placeThenRequestBill({
      place: async () => true,
      requestBill: async () => false,
    });
    expect(result).toBe("request_failed");
  });

  it("succeeds when both steps pass", async () => {
    const result = await placeThenRequestBill({
      place: async () => true,
      requestBill: async () => true,
    });
    expect(result).toBe("ok");
  });
});
