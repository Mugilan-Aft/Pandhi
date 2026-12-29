/**
 * A discount marked for approval: an owner or manager applies it, a cashier
 * asks for it. The answer comes from the manager's own sign-in, so the order
 * waits in its tab and the cashier takes the next guest. Postgres decides
 * whether the discount may be on the bill (app.check_bill_discounts).
 */
export type DiscountRequest = {
  id: string;
  ruleId: string;
  orderRef: string;
  status: string;
  createdAt: string;
  updatedAt: string;
};

export type RequestState = "pending" | "approved" | "declined";

const HOUR = 60 * 60 * 1000;

/** An open order is known by its first line, also after a tab is reused. */
export function orderRefOf(lines: readonly { key: string }[]): string | null {
  return lines[0]?.key ?? null;
}

/**
 * Where this order's request for a discount stands, or null when it has to be
 * asked. Requests end after 2 hours, an approval 1 hour after the answer.
 */
export function requestState(
  requests: readonly DiscountRequest[],
  ruleId: string,
  lines: readonly { key: string }[],
  now: number,
): RequestState | null {
  const keys = new Set(lines.map((line) => line.key));
  const last = requests
    .filter(
      (request) => request.ruleId === ruleId && keys.has(request.orderRef),
    )
    .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt))[0];
  if (!last) {
    return null;
  }
  switch (last.status) {
    case "pending":
      return now - Date.parse(last.createdAt) < 2 * HOUR ? "pending" : null;
    case "approved":
      return now - Date.parse(last.updatedAt) < HOUR ? "approved" : null;
    case "declined":
      return "declined";
    default:
      return null;
  }
}

/** What the discount button says next to the name. */
export const requestNote: Record<RequestState | "ask", string> = {
  ask: "ask a manager",
  pending: "waiting for a manager",
  approved: "approved",
  declined: "declined, ask again",
};
