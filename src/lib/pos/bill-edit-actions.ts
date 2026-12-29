"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { billReasonCodes } from "@/lib/billing/schema";
import { createClient } from "@/lib/db/server";
import { dispatchBillNotices } from "@/lib/notifications/adapter";
import {
  cartFromBillLines,
  editBlockReason,
  editProposal,
  type BillLineRow,
} from "@/lib/pos/bill-edit";

/**
 * Revising a printed bill before payment, under the same number and token
 * (docs/bill-revisions.md). Postgres prices it and decides whether a
 * manager must approve it.
 */

const reviseSchema = z
  .object({
    billId: z.uuid(),
    /** The revision the till showed: another device may have moved on. */
    expectedRevision: z.number().int().min(1),
    lines: z
      .array(
        z
          .object({
            variantId: z.uuid(),
            addonIds: z.array(z.uuid()).max(30),
            qty: z.number().int().min(1).max(999),
            note: z.string().trim().max(120),
          })
          .strict(),
      )
      .min(1)
      .max(200),
    discountIds: z.array(z.uuid()).max(20),
    orderNote: z.string().trim().max(200),
    reasonCode: z.enum(billReasonCodes),
    reason: z.string().trim().min(1).max(200),
  })
  .strict();

export type BillReviseInput = z.infer<typeof reviseSchema>;

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

/** The bill's items, discounts and place, to load into the cart. */
export async function loadBillForEdit(billId: string) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z.uuid().safeParse(billId);
  if (!parsed.success) {
    return { edit: null, error: "Bill was not found." };
  }
  const db = await createClient();
  const [bill, lines, payments] = await Promise.all([
    db
      .from("bills")
      .select(
        "id, bill_no, revision_no, status, total_paise, order_type, floor_id, discount_rule_ids, note",
      )
      .eq("id", parsed.data)
      .maybeSingle(),
    db
      .from("bill_lines")
      .select(
        "id, kind, variant_id, addon_snapshot, qty, note, item_name, variant_name",
      )
      .eq("bill_id", parsed.data)
      .order("sort_order"),
    db
      .from("payments")
      .select("id", { count: "exact", head: true })
      .eq("bill_id", parsed.data),
  ]);
  if (bill.error || lines.error || payments.error) {
    return {
      edit: null,
      error:
        failure(bill.error ?? lines.error ?? payments.error) ??
        "The bill could not be read.",
    };
  }
  if (!bill.data) {
    return { edit: null, error: "Bill was not found." };
  }
  const blocked = editBlockReason({
    status: bill.data.status,
    paymentCount: payments.count ?? 0,
  });
  if (blocked) {
    return { edit: null, error: blocked };
  }
  return {
    edit: {
      billId: bill.data.id,
      billNo: bill.data.bill_no,
      revisionNo: bill.data.revision_no,
      totalPaise: bill.data.total_paise,
      orderType: bill.data.order_type,
      floorId: bill.data.floor_id,
      discountIds: bill.data.discount_rule_ids ?? [],
      orderNote: bill.data.note ?? "",
      lines: cartFromBillLines((lines.data ?? []) as BillLineRow[]),
    },
    error: null,
  };
}

/**
 * Revises the bill, or, when a manager must approve a cashier's change,
 * stores it as a request. The bill number and token never change.
 */
export async function reviseOpenBill(input: unknown) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = reviseSchema.safeParse(input);
  if (!parsed.success) {
    return { result: null, error: "Check the items and the reason." };
  }
  const proposal = editProposal(
    parsed.data.lines,
    parsed.data.discountIds,
    parsed.data.orderNote,
  );
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("revise_open_bill", {
    p_bill_id: parsed.data.billId,
    p_expected_revision: parsed.data.expectedRevision,
    p_lines: proposal.lines,
    p_discount_ids: proposal.discount_ids,
    p_notes: proposal.notes,
    p_order_note: proposal.order_note,
    p_reason_code: parsed.data.reasonCode,
    p_reason: parsed.data.reason,
  });
  if (error) {
    return { result: null, error: error.message };
  }
  await dispatchBillNotices(data);
  const answer = z
    .discriminatedUnion("status", [
      z.object({
        status: z.literal("revised"),
        id: z.uuid(),
        bill_no: z.string(),
        revision_no: z.number().int(),
        total_paise: z.number(),
      }),
      z.object({
        status: z.literal("pending"),
        id: z.uuid(),
        revision_no: z.number().int(),
      }),
    ])
    .safeParse(data);
  if (!answer.success) {
    return { result: null, error: "The revised bill could not be read." };
  }
  return {
    result:
      answer.data.status === "revised"
        ? {
            status: "revised" as const,
            billId: answer.data.id,
            billNo: answer.data.bill_no,
            revisionNo: answer.data.revision_no,
            totalPaise: answer.data.total_paise,
          }
        : {
            status: "pending" as const,
            billId: answer.data.id,
            revisionNo: answer.data.revision_no,
          },
    error: null,
  };
}
