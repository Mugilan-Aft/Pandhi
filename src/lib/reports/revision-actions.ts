"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";

/** Revised bills and a bill's revision history (docs/bill-revisions.md). */

const rangeSchema = z
  .object({
    from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  })
  .strict();

const revisedBillSchema = z.object({
  billId: z.uuid(),
  billNo: z.string(),
  businessDate: z.string(),
  status: z.string(),
  revisions: z.number().int(),
  firstTotalPaise: z.number(),
  lastTotalPaise: z.number(),
  changePaise: z.number(),
  revisedBy: z.string().nullable(),
  isFlagged: z.boolean(),
});

export type RevisedBill = z.infer<typeof revisedBillSchema>;

export async function loadRevisedBills(input: unknown): Promise<{
  rows: RevisedBill[];
  flagAfter: number | null;
  error: string | null;
}> {
  await requireStaff(["owner", "manager"]);
  const parsed = rangeSchema.safeParse(input);
  if (!parsed.success) {
    return { rows: [], flagAfter: null, error: "Choose a date range." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("revised_bills_report", {
    p_from: parsed.data.from,
    p_to: parsed.data.to,
  });
  if (error) {
    return { rows: [], flagAfter: null, error: error.message };
  }
  const read = z
    .object({ flagAfter: z.number().int(), rows: z.array(revisedBillSchema) })
    .safeParse(data);
  return read.success
    ? { rows: read.data.rows, flagAfter: read.data.flagAfter, error: null }
    : { rows: [], flagAfter: null, error: "Revised bills could not be read." };
}

export type BillRevision = {
  revisionNo: number;
  createdAt: string;
  totalPaise: number;
  previousTotalPaise: number | null;
  reason: string | null;
  editedBy: string;
  approvedBy: string | null;
  lines: { itemName: string; variantName: string; qty: number }[];
};

/** Every revision of one bill, oldest first. */
export async function loadBillRevisions(
  billId: string,
): Promise<{ revisions: BillRevision[]; error: string | null }> {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z.uuid().safeParse(billId);
  if (!parsed.success) {
    return { revisions: [], error: "Bill was not found." };
  }
  const db = await createClient();
  const [revisions, people] = await Promise.all([
    db
      .from("bill_revisions")
      .select(
        "revision_no, created_at, total_paise, previous_total_paise, reason, edited_by, approved_by, snapshot",
      )
      .eq("bill_id", parsed.data)
      .order("revision_no"),
    db.from("staff").select("user_id, display_name"),
  ]);
  if (revisions.error) {
    return { revisions: [], error: revisions.error.message };
  }
  const name = new Map(
    (people.data ?? []).map((person) => [person.user_id, person.display_name]),
  );
  const lineSchema = z.object({
    item_name: z.string(),
    variant_name: z.string().nullable().optional(),
    qty: z.number(),
  });
  return {
    revisions: (revisions.data ?? []).map((row) => {
      const lines = z
        .object({ lines: z.array(lineSchema) })
        .safeParse(row.snapshot);
      return {
        revisionNo: row.revision_no,
        createdAt: row.created_at,
        totalPaise: row.total_paise,
        previousTotalPaise: row.previous_total_paise,
        reason: row.reason,
        editedBy: (row.edited_by && name.get(row.edited_by)) || "Staff",
        approvedBy: row.approved_by
          ? (name.get(row.approved_by) ?? "Staff")
          : null,
        lines: lines.success
          ? lines.data.lines.map((line) => ({
              itemName: line.item_name,
              variantName: line.variant_name ?? "",
              qty: line.qty,
            }))
          : [],
      };
    }),
    error: null,
  };
}
