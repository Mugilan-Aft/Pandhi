"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { rupeesToPaise } from "@/lib/money/rupees";
import type { Json } from "@/lib/db/database.types";
import { createClient } from "@/lib/db/server";
import { sumDenominationsPaise } from "@/lib/shifts/denominations";
import {
  cashDenominationsSchema,
  shiftChecklistsSchema,
  shiftDeskSchema,
  shiftReportSchema,
  type CashDenominations,
  type ShiftChecklists,
  type ShiftDesk,
  type ShiftReport,
} from "@/lib/shifts/schema";

const shiftRoles = ["owner", "manager", "cashier"] as const;

function failure(error: { message: string } | null) {
  return error ? error.message : null;
}

export async function loadShiftDesk(
  terminalId: string,
): Promise<{ desk: ShiftDesk; error: null } | { error: string }> {
  await requireStaff(shiftRoles);
  const parsedId = z.uuid().safeParse(terminalId);
  if (!parsedId.success) {
    return { error: "Choose a terminal." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("shift_desk", { p_terminal_id: parsedId.data });
  if (error) {
    return { error: error.message };
  }
  const desk = shiftDeskSchema.safeParse(data);
  if (!desk.success) {
    return { error: "The shift could not be read." };
  }
  return { desk: desk.data, error: null };
}

export async function openShift(input: {
  terminalId: string;
  openingRupees: string;
  checkedIds?: string[];
}): Promise<{ report: ShiftReport | null; error: string | null }> {
  await requireStaff(shiftRoles);
  const terminalId = z.uuid().safeParse(input.terminalId);
  const opening = rupeesToPaise(input.openingRupees);
  const checked = z.array(z.uuid()).safeParse(input.checkedIds ?? []);
  if (!terminalId.success || opening === null) {
    return { report: null, error: "Enter the opening cash for this terminal." };
  }
  if (!checked.success) {
    return { report: null, error: "Complete the opening checklist." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("open_shift", {
    p_terminal_id: terminalId.data,
    p_opening_cash_paise: opening,
    p_checked_ids: checked.data,
  });
  if (error) {
    return { report: null, error: failure(error) };
  }
  const report = shiftReportSchema.safeParse(data);
  return {
    report: report.success ? report.data : null,
    error: report.success ? null : "The shift could not be read.",
  };
}

export async function recordCashDrop(input: {
  shiftId: string;
  amountRupees: string;
  note: string;
}): Promise<{ report: ShiftReport | null; error: string | null }> {
  await requireStaff(shiftRoles);
  const shiftId = z.uuid().safeParse(input.shiftId);
  const amount = rupeesToPaise(input.amountRupees);
  if (!shiftId.success || amount === null || amount <= 0) {
    return { report: null, error: "Enter the cash removed from the drawer." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("record_cash_drop", {
    p_shift_id: shiftId.data,
    p_amount_paise: amount,
    p_note: input.note,
  });
  if (error) {
    return { report: null, error: failure(error) };
  }
  const report = shiftReportSchema.safeParse(data);
  return {
    report: report.success ? report.data : null,
    error: report.success ? null : "The shift could not be read.",
  };
}

export async function closeShift(input: {
  shiftId: string;
  countedRupees?: string;
  denominations?: CashDenominations;
  handoverNote: string;
  checkedIds?: string[];
}): Promise<{ report: ShiftReport | null; error: string | null }> {
  await requireStaff(shiftRoles);
  const shiftId = z.uuid().safeParse(input.shiftId);
  const checked = z.array(z.uuid()).safeParse(input.checkedIds ?? []);
  let counted: number | null = null;
  let storedDenominations: CashDenominations | null = null;

  if (input.denominations !== undefined) {
    const parsedDenoms = cashDenominationsSchema.safeParse(input.denominations);
    if (!parsedDenoms.success) {
      return { report: null, error: "Check the cash denomination counts." };
    }
    storedDenominations = parsedDenoms.data;
    counted = sumDenominationsPaise(parsedDenoms.data);
  } else if (input.countedRupees !== undefined) {
    counted = rupeesToPaise(input.countedRupees);
  }

  if (!shiftId.success || counted === null) {
    return { report: null, error: "Enter the counted cash." };
  }
  if (!checked.success) {
    return { report: null, error: "Complete the closing checklist." };
  }

  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("close_shift", {
    p_shift_id: shiftId.data,
    p_counted_cash_paise: counted,
    p_handover_note: input.handoverNote,
    p_checked_ids: checked.data,
    p_denominations: (storedDenominations ?? null) as Json,
  });
  if (error) {
    return { report: null, error: failure(error) };
  }
  const report = shiftReportSchema.safeParse(data);
  return {
    report: report.success ? report.data : null,
    error: report.success ? null : "The shift report could not be read.",
  };
}

export async function saveShiftChecklists(input: {
  opening: string[];
  closing: string[];
}): Promise<{ checklists: ShiftChecklists | null; error: string | null }> {
  await requireStaff(["owner"]);
  const parsed = z
    .object({
      opening: z.array(z.string().trim().min(1).max(120)).max(30),
      closing: z.array(z.string().trim().min(1).max(120)).max(30),
    })
    .safeParse(input);
  if (!parsed.success) {
    return {
      checklists: null,
      error: "Checklist items must be non-empty up to 120 characters.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_shift_checklists", {
    p_opening: parsed.data.opening,
    p_closing: parsed.data.closing,
  });
  if (error) {
    return { checklists: null, error: failure(error) };
  }
  const checklists = shiftChecklistsSchema.safeParse(data);
  return {
    checklists: checklists.success ? checklists.data : null,
    error: checklists.success ? null : "Checklists could not be read.",
  };
}
