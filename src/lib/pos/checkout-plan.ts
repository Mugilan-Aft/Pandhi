import type { OrderType } from "@/lib/billing/schema";
import { rupeesToPaise } from "@/lib/money/rupees";

/**
 * Decisions behind the single checkout popup, kept pure so each is tested.
 * Nothing here adds or subtracts money: the total and the split remainder
 * come from Postgres, typed amounts are only parsed and compared.
 */

/** Where the guest eats: AC hall at a table, Non-AC hall, or takeaway. */
export type CheckoutKind = "ac" | "non_ac" | "takeaway";

export const checkoutKindLabel: Record<CheckoutKind, string> = {
  ac: "AC",
  non_ac: "Non-AC",
  takeaway: "Takeaway",
};

export type CheckoutKindOption = {
  value: CheckoutKind;
  label: string;
};

/**
 * AC, Non-AC and Takeaway, always in this order and always enabled. Non-AC
 * needs no room, and its table is optional; AC asks for a table next, and when none is
 * free that is the reason Complete is blocked.
 */
export function checkoutKindOptions(): CheckoutKindOption[] {
  return (["ac", "non_ac", "takeaway"] as const).map((value) => ({
    value,
    label: checkoutKindLabel[value],
  }));
}

/** Where a dine-in guest sits, stored on the bill. */
export type ServiceArea = "ac" | "non_ac";

/** Above this many free tables the AC table choice becomes a dropdown. */
export const TABLE_BUTTON_LIMIT = 12;

/**
 * Why "Print bill" or "Complete payment" cannot be pressed yet, or null. Shown
 * as text beside the button. The first reason that applies wins.
 */
export function completeBlockReason(state: {
  isOffline: boolean;
  hasOpenShift: boolean;
  /** Settling an existing bill: order type and table are already fixed. */
  isSettling: boolean;
  kind: CheckoutKind | null;
  tableId: string | null;
  /** At least one AC table is free to seat this order. */
  hasFreeAcTable: boolean;
  isQuoteReady: boolean;
  /** Cash still to collect, from the server; 0 or null when covered. */
  shortPaise: number | null;
  hasPendingUpi: boolean;
  /** The next step prints the bill; the payment comes after it. */
  isPrinting: boolean;
  /** The bill changed after print and nobody said why yet. */
  needsChangeReason: boolean;
}): string | null {
  if (state.isOffline) {
    return "No internet connection";
  }
  if (!state.hasOpenShift) {
    return "Open a shift first";
  }
  if (!state.isSettling && state.kind === null) {
    return "Order type is required";
  }
  if (!state.isSettling && state.kind === "ac" && !state.tableId) {
    return state.hasFreeAcTable ? "Choose a table" : "No free AC table";
  }
  if (!state.isQuoteReady) {
    return "Updating the total";
  }
  if (state.isPrinting) {
    return null;
  }
  if (state.shortPaise !== null && state.shortPaise > 0) {
    return "Amount received is less than the total";
  }
  if (state.hasPendingUpi) {
    return "Confirm the pending UPI payment";
  }
  if (state.needsChangeReason) {
    return "Say why the bill changed";
  }
  return null;
}

/** The order fields a choice sends to the quote and the bill. */
export function orderFields(
  kind: CheckoutKind,
  ids: {
    tableId: string | null;
    tableFloorId: string | null;
    counterRoomId: string | null;
  },
): {
  orderType: OrderType;
  tableId: string | null;
  floorId: string | null;
  serviceArea: ServiceArea | null;
} {
  if (kind === "takeaway") {
    return {
      orderType: "takeaway",
      tableId: null,
      floorId: null,
      serviceArea: null,
    };
  }
  if (kind === "non_ac") {
    // Dine-in with an optional table. Without one, a Non-AC room, if one is
    // set up, only supplies its prices; none is needed.
    return {
      orderType: "dine_in",
      tableId: ids.tableId,
      floorId: ids.tableId ? ids.tableFloorId : ids.counterRoomId,
      serviceArea: "non_ac",
    };
  }
  return {
    orderType: "dine_in",
    tableId: ids.tableId,
    floorId: ids.tableId ? ids.tableFloorId : null,
    serviceArea: "ac",
  };
}

export type TenderMethod = "cash" | "upi" | "card";

export const tenderMethodLabel: Record<TenderMethod, string> = {
  cash: "Cash",
  upi: "UPI",
  card: "Card",
};

/** What the cashier typed for one payment row. */
export type TenderRow = {
  method: TenderMethod;
  /** Split only: the first row's amount. */
  amount: string;
  /** Cash only: what the guest handed over. Empty means exact. */
  received: string;
};

export type PlannedTender = {
  method: TenderMethod;
  amountPaise: number;
  /** Cash only. */
  receivedPaise?: number;
};

export type TenderProblem =
  "no_method" | "short" | "split_amount" | "split_pending" | "same_method";

export const tenderProblemMessage: Record<TenderProblem, string> = {
  no_method: "Choose Cash, UPI or Card.",
  short: "Cash received is less than the amount due.",
  split_amount: "Enter the first payment, less than the total.",
  split_pending: "Working out the second payment…",
  same_method: "Split between two different methods.",
};

function planned(
  method: TenderMethod,
  amountPaise: number,
  receivedText: string,
): PlannedTender | null {
  if (method !== "cash") {
    return { method, amountPaise };
  }
  const typed = receivedText.trim() ? rupeesToPaise(receivedText) : null;
  const receivedPaise = typed ?? amountPaise;
  if (receivedPaise < amountPaise) {
    return null;
  }
  return { method, amountPaise, receivedPaise };
}

export function planTenders(input: {
  split: boolean;
  rows: TenderRow[];
  /** The bill total from the server quote. */
  duePaise: number;
  /** Split only: the server's remainder after the first row. */
  remainderPaise?: number | null;
}):
  | { ok: true; payments: PlannedTender[] }
  | { ok: false; reason: TenderProblem } {
  const [first, second] = input.rows;
  if (!first) {
    return { ok: false, reason: "no_method" };
  }

  if (!input.split) {
    const only = planned(first.method, input.duePaise, first.received);
    return only
      ? { ok: true, payments: [only] }
      : { ok: false, reason: "short" };
  }

  if (!second) {
    return { ok: false, reason: "no_method" };
  }
  if (first.method === second.method) {
    return { ok: false, reason: "same_method" };
  }
  const firstPaise = rupeesToPaise(first.amount);
  if (firstPaise === null || firstPaise <= 0 || firstPaise >= input.duePaise) {
    return { ok: false, reason: "split_amount" };
  }
  const rest = input.remainderPaise;
  if (rest === null || rest === undefined || rest <= 0) {
    return { ok: false, reason: "split_pending" };
  }
  const one = planned(first.method, firstPaise, first.received);
  const two = planned(second.method, rest, second.received);
  if (!one || !two) {
    return { ok: false, reason: "short" };
  }
  return { ok: true, payments: [one, two] };
}
