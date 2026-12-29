import type { OrderType } from "@/lib/billing/schema";

/**
 * The order type a new cart quotes with before checkout asks for one.
 * Counter sales are mostly takeaway, so that wins when it is enabled.
 */
export function defaultOrderType(enabled: readonly OrderType[]): OrderType {
  if (enabled.includes("takeaway")) {
    return "takeaway";
  }
  return enabled[0] ?? "takeaway";
}

export function pickTopDiscounts<T extends { id: string }>(
  discounts: readonly T[],
  rankedIds: readonly string[],
  limit = 3,
): T[] {
  if (limit <= 0 || discounts.length === 0) {
    return [];
  }
  const byId = new Map(discounts.map((rule) => [rule.id, rule]));
  const picked: T[] = [];
  const seen = new Set<string>();

  for (const id of rankedIds) {
    const match = byId.get(id);
    if (match && !seen.has(id)) {
      picked.push(match);
      seen.add(id);
      if (picked.length >= limit) {
        return picked;
      }
    }
  }

  for (const rule of discounts) {
    if (!seen.has(rule.id)) {
      picked.push(rule);
      seen.add(rule.id);
      if (picked.length >= limit) {
        return picked;
      }
    }
  }

  return picked;
}

export function canPerformBillAction(
  role: "owner" | "manager" | "cashier" | "captain",
  action: "edit" | "return" | "delete" | "refund",
): boolean {
  if (action === "delete" || action === "refund") {
    return role === "owner" || role === "manager";
  }
  return role === "owner" || role === "manager" || role === "cashier";
}

export function formatReservationBanner(
  reservation: {
    guestName: string;
    partySize: number;
    reservedFor: string;
  },
  timeZone = "Asia/Kolkata",
): string {
  const date = new Date(reservation.reservedFor);
  const timeText = Number.isNaN(date.getTime())
    ? reservation.reservedFor
    : new Intl.DateTimeFormat("en-US", {
        hour: "numeric",
        minute: "2-digit",
        hour12: true,
        timeZone,
      }).format(date);
  return `Reserved ${timeText}, ${reservation.guestName}, ${reservation.partySize}`;
}
