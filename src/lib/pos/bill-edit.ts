import type { CartLine } from "@/app/(staff)/pos/register-parts/types";
import { itemLabel } from "@/lib/menu/variant-label";

/**
 * Editing a printed bill before payment (docs/bill-edit-before-payment.md).
 * The printed bill is never changed: Postgres voids it and issues a new one
 * from the corrected cart. Nothing here decides money.
 */

export const EDIT_REASONS = [
  { value: "wrong_item", label: "Wrong item" },
  { value: "customer_changed_mind", label: "Guest changed the order" },
  { value: "duplicate", label: "Entered twice" },
  { value: "quality", label: "Food problem" },
  { value: "other", label: "Other" },
] as const;

export type EditReasonCode = (typeof EDIT_REASONS)[number]["value"];

/** The reason as it is logged, or null until it is complete. */
export function editReasonText(
  code: string | null,
  other: string,
): string | null {
  if (code === "other") {
    const text = other.trim().replace(/\s+/g, " ");
    return text.replace(/[^\p{L}]/gu, "").length >= 3
      ? text.slice(0, 200)
      : null;
  }
  return EDIT_REASONS.find((reason) => reason.value === code)?.label ?? null;
}

/** Why Edit items is not offered for this bill, or null. */
export function editBlockReason(bill: {
  status: string;
  paymentCount: number;
}): string | null {
  if (bill.status !== "open") {
    return "Only an open bill can be edited before payment.";
  }
  if (bill.paymentCount > 0) {
    return "This bill already has a payment, so it cannot be edited.";
  }
  return null;
}

export type BillLineRow = {
  id: string;
  kind: string;
  variant_id: string | null;
  addon_snapshot: unknown;
  qty: number;
  note: string | null;
  item_name: string;
  variant_name: string;
};

function addonIdsOf(snapshot: unknown): string[] {
  return Array.isArray(snapshot)
    ? snapshot.flatMap((addon: unknown) => {
        const id = (addon as { addon_id?: unknown } | null)?.addon_id;
        return typeof id === "string" ? [id] : [];
      })
    : [];
}

/** The bill's items as cart lines, in order. */
export function cartFromBillLines(rows: readonly BillLineRow[]): CartLine[] {
  return rows.flatMap((row) =>
    row.kind === "item" && row.variant_id
      ? [
          {
            key: row.id,
            variantId: row.variant_id,
            addonIds: addonIdsOf(row.addon_snapshot),
            qty: row.qty,
            note: row.note ?? "",
            label: itemLabel(row.item_name, row.variant_name),
            itemName: row.item_name,
            variantName: row.variant_name,
            imageUrl: null,
          },
        ]
      : [],
  );
}

export type EditProposal = {
  lines: { variant_id: string; addon_ids: string[]; qty: number }[];
  discount_ids: string[];
  notes: string[];
  order_note: string;
};

/** The corrected order as the database takes it. */
export function editProposal(
  lines: readonly Pick<CartLine, "variantId" | "addonIds" | "qty" | "note">[],
  discountIds: readonly string[],
  orderNote: string,
): EditProposal {
  return {
    lines: lines.map((line) => ({
      variant_id: line.variantId,
      addon_ids: [...line.addonIds],
      qty: line.qty,
    })),
    discount_ids: [...discountIds],
    notes: lines.map((line) => line.note),
    order_note: orderNote,
  };
}
