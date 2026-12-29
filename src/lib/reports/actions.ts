"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { gstCsv, reportToCsv, reportToXlsx } from "@/lib/reports/export";
import { withVoidReasons } from "@/lib/reports/void-reasons";
import {
  boardRanges,
  bulkBillSchema,
  dashboardBoardSchema,
  directorySchema,
  exceptionSummarySchema,
  reportKinds,
  reportSchema,
  type ReportKind,
} from "@/lib/reports/schema";
import { createClient } from "@/lib/db/server";

const managerRoles = ["owner", "manager"] as const;
const cashierDesk = ["owner", "manager", "cashier"] as const;
const pageSize = 50;
const exportSize = 5000;

const filterSchema = z
  .object({
    kind: z.enum(reportKinds),
    from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    terminalId: z.uuid().nullable(),
    staffId: z.uuid().nullable(),
    offset: z.number().int().min(0),
  })
  .strict();

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

async function readReport(
  kind: ReportKind | "gst_detail",
  from: string,
  to: string,
  terminalId: string | null,
  staffId: string | null,
  limit: number,
  offset: number,
) {
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("run_report", {
    p_kind: kind,
    p_from: from,
    p_to: to,
    p_terminal_id: terminalId as string,
    p_staff_id: staffId as string,
    p_limit: limit,
    p_offset: offset,
  });
  if (error || data === null) {
    return { error: error?.message ?? "The report could not be read." };
  }
  const parsed = reportSchema.safeParse(data);
  if (!parsed.success) {
    return { error: "The report could not be read." };
  }
  if (kind === "void" && parsed.data.rows.length > 0) {
    const ids = parsed.data.rows.flatMap((row) =>
      typeof row.id === "string" ? [row.id] : [],
    );
    const { data: events, error: eventError } = await db
      .from("bill_events")
      .select("bill_id, action, reason, after, at")
      .in("bill_id", ids)
      .in("action", ["voided", "returned"]);
    if (eventError) {
      return { error: eventError.message };
    }
    return {
      report: {
        ...parsed.data,
        rows: withVoidReasons(parsed.data.rows, events ?? []),
      },
    };
  }
  return { report: parsed.data };
}

const exceptionRangeSchema = z
  .object({
    from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  })
  .strict();

/** Per staff member: discounts, edits, deletes, returns, refunds, wastage, UPI without UTR. */
export async function loadExceptions(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = exceptionRangeSchema.safeParse(input);
  if (!parsed.success) {
    return { summary: null, error: "Choose a date range." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("exception_summary", {
    p_from: parsed.data.from,
    p_to: parsed.data.to,
    p_print_changes: true,
  });
  if (error || data === null) {
    return {
      summary: null,
      error: error?.message ?? "Exceptions could not be read.",
    };
  }
  const summary = exceptionSummarySchema.safeParse(data);
  if (!summary.success) {
    return { summary: null, error: "Exceptions could not be read." };
  }
  return { summary: summary.data, error: null };
}

export async function loadReportDirectory() {
  await requireStaff(managerRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("report_directory");
  if (error || data === null) {
    return { error: failure(error) ?? "Filters could not be read." };
  }
  const parsed = directorySchema.safeParse(data);
  if (!parsed.success) {
    return { error: "Filters could not be read." };
  }
  return { directory: parsed.data };
}

export async function loadReport(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = filterSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a report and a date range." };
  }
  return readReport(
    parsed.data.kind,
    parsed.data.from,
    parsed.data.to,
    parsed.data.terminalId,
    parsed.data.staffId,
    pageSize,
    parsed.data.offset,
  );
}

async function readAll(
  kind: ReportKind | "gst_detail",
  from: string,
  to: string,
  terminalId: string | null,
  staffId: string | null,
) {
  const first = await readReport(
    kind,
    from,
    to,
    terminalId,
    staffId,
    exportSize,
    0,
  );
  if (!("report" in first) || !first.report) {
    return first;
  }
  const rows = [...first.report.rows];
  let offset = exportSize;
  while (offset < first.report.totalCount && offset < exportSize * 4) {
    const next = await readReport(
      kind,
      from,
      to,
      terminalId,
      staffId,
      exportSize,
      offset,
    );
    if (!("report" in next) || !next.report) {
      return next;
    }
    rows.push(...next.report.rows);
    offset += exportSize;
  }
  return { report: { ...first.report, rows } };
}

export async function exportReportCsv(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = filterSchema.omit({ offset: true }).safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a report and a date range." };
  }
  const loaded = await readAll(
    parsed.data.kind,
    parsed.data.from,
    parsed.data.to,
    parsed.data.terminalId,
    parsed.data.staffId,
  );
  if (!("report" in loaded) || !loaded.report) {
    return {
      error: "error" in loaded ? loaded.error : "The report could not be read.",
    };
  }
  return {
    filename: `${parsed.data.kind}-${parsed.data.from}.csv`,
    csv: reportToCsv(loaded.report),
  };
}

export async function exportReportXlsx(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = filterSchema.omit({ offset: true }).safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a report and a date range." };
  }
  const loaded = await readAll(
    parsed.data.kind,
    parsed.data.from,
    parsed.data.to,
    parsed.data.terminalId,
    parsed.data.staffId,
  );
  if (!("report" in loaded) || !loaded.report) {
    return {
      error: "error" in loaded ? loaded.error : "The report could not be read.",
    };
  }
  const bytes = await reportToXlsx(loaded.report);
  return {
    filename: `${parsed.data.kind}-${parsed.data.from}.xlsx`,
    base64: Buffer.from(bytes).toString("base64"),
  };
}

export async function exportGstCsv(input: unknown) {
  const staff = await requireStaff(managerRoles);
  const parsed = filterSchema
    .omit({ offset: true, kind: true })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a date range." };
  }
  const db = await createClient();
  const restaurant = await db
    .from("restaurants")
    .select("gstin")
    .eq("id", staff.restaurantId)
    .maybeSingle();
  const loaded = await readAll(
    "gst_detail",
    parsed.data.from,
    parsed.data.to,
    parsed.data.terminalId,
    parsed.data.staffId,
  );
  if (!("report" in loaded) || !loaded.report) {
    return {
      error:
        "error" in loaded ? loaded.error : "The GST file could not be read.",
    };
  }
  return {
    filename: `gst-${parsed.data.from}.csv`,
    csv: gstCsv(restaurant.data?.gstin ?? "", loaded.report),
  };
}

const boardInputSchema = z
  .object({
    range: z.enum(boardRanges),
    from: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .nullable(),
    to: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .nullable(),
  })
  .strict();

const complaintInputSchema = z
  .object({
    source: z.enum(["feedback", "bill"]),
    id: z.uuid(),
  })
  .strict();

export async function loadDashboardBoard(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = boardInputSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a date range." };
  }
  const db = await createClient();
  const [{ data, error }, open] = await Promise.all([
    db.schema("app").rpc("dashboard_board", {
      p_range: parsed.data.range,
      p_from: parsed.data.from ?? undefined,
      p_to: parsed.data.to ?? undefined,
    }),
    // The function also counts paid bills whose kitchen items were never
    // marked served. Nothing marks them now, so count the open bills.
    db
      .from("bills")
      .select("id", { count: "exact", head: true })
      .eq("status", "open"),
  ]);
  if (error || data === null || open.error || open.count === null) {
    return {
      error: failure(error ?? open.error) ?? "The dashboard could not be read.",
    };
  }
  const board = dashboardBoardSchema.safeParse(data);
  if (!board.success) {
    return { error: "The dashboard could not be read." };
  }
  return { board: { ...board.data, openOrders: open.count } };
}

export async function solveComplaint(input: unknown) {
  await requireStaff(managerRoles);
  const parsed = complaintInputSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "That complaint is not open." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("solve_complaint", {
    p_source: parsed.data.source,
    p_id: parsed.data.id,
  });
  if (error) {
    return { error: failure(error) ?? "The complaint could not be solved." };
  }
  return { ok: true as const };
}

export async function loadBulkBills(input: unknown) {
  await requireStaff(cashierDesk);
  const parsed = filterSchema
    .omit({ offset: true, kind: true })
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a date range." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("bulk_settled_bills", {
    p_from: parsed.data.from,
    p_to: parsed.data.to,
    p_terminal_id: parsed.data.terminalId as string,
    p_staff_id: parsed.data.staffId as string,
  });
  if (error || data === null) {
    return { error: failure(error) ?? "The bills could not be read." };
  }
  const bills = bulkBillSchema.safeParse(data);
  if (!bills.success) {
    return { error: "The bills could not be read." };
  }
  return { bills: bills.data };
}
