"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import {
  expenseDirectorySchema,
  type ExpenseDirectory,
} from "@/lib/expenses/schema";
import { rupeesToPaise } from "@/lib/money/rupees";
import { putObject } from "@/lib/storage/objects";
import { createClient } from "@/lib/db/server";

const expenseRoles = ["owner", "manager", "cashier"] as const;

function failure(error: { message: string } | null) {
  return error ? error.message : null;
}

export async function loadExpenses(): Promise<
  { directory: ExpenseDirectory; error: null } | { error: string }
> {
  await requireStaff(expenseRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("expense_directory");
  if (error) {
    return { error: error.message };
  }
  const directory = expenseDirectorySchema.safeParse(data);
  if (!directory.success) {
    return { error: "Expenses could not be read." };
  }
  return { directory: directory.data, error: null };
}

export async function saveExpense(input: {
  categoryId: string;
  amountRupees: string;
  paymentMode: string;
  vendorId: string | null;
  shiftId: string | null;
  note: string;
  recurrence: string;
  nextDueOn: string;
}): Promise<{ error: string | null }> {
  await requireStaff(expenseRoles);
  const categoryId = z.uuid().safeParse(input.categoryId);
  const amount = rupeesToPaise(input.amountRupees);
  if (!categoryId.success || amount === null || amount <= 0) {
    return { error: "Choose a category and enter an amount." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_expense", {
    p_category_id: categoryId.data,
    p_amount_paise: amount,
    p_payment_mode: input.paymentMode,
    p_vendor_id: input.vendorId as string,
    p_shift_id: input.shiftId as string,
    p_note: input.note,
    p_recurrence: input.recurrence,
    p_next_due_on: (input.nextDueOn.trim() === ""
      ? null
      : input.nextDueOn) as string,
  });
  return { error: failure(error) };
}

export async function saveExpensePolicy(limitRupees: string): Promise<{
  error: string | null;
}> {
  await requireStaff(["owner", "manager"]);
  const limit = rupeesToPaise(limitRupees);
  if (limit === null) {
    return { error: "Enter the approval limit." };
  }
  const db = await createClient();
  const { error } = await db
    .schema("app")
    .rpc("save_expense_policy", { p_approval_limit_paise: limit });
  return { error: failure(error) };
}

export async function saveExpenseCategory(input: {
  categoryId: string | null;
  name: string;
  active: boolean;
}): Promise<{ error: string | null }> {
  await requireStaff(["owner", "manager"]);
  const db = await createClient();
  const { error } = await db.schema("app").rpc("save_expense_category", {
    p_category_id: input.categoryId as string,
    p_name: input.name,
    p_active: input.active,
  });
  return { error: failure(error) };
}

export async function decideExpense(input: {
  expenseId: string;
  approve: boolean;
}): Promise<{ error: string | null }> {
  await requireStaff(["owner", "manager"]);
  const expenseId = z.uuid().safeParse(input.expenseId);
  if (!expenseId.success) {
    return { error: "Expense was not found." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("decide_expense", {
    p_expense_id: expenseId.data,
    p_approve: input.approve,
  });
  return { error: failure(error) };
}

const allowedTypes = new Set([
  "image/jpeg",
  "image/png",
  "image/webp",
  "application/pdf",
]);

export async function uploadExpenseAttachment(input: {
  expenseId: string;
  file: File;
}): Promise<{ error: string | null }> {
  const staff = await requireStaff(expenseRoles);
  const expenseId = z.uuid().safeParse(input.expenseId);
  if (!expenseId.success) {
    return { error: "Expense was not found." };
  }
  if (!allowedTypes.has(input.file.type) || input.file.size > 5_000_000) {
    return { error: "Attach a PDF or image up to 5 MB." };
  }
  const safeName = input.file.name
    .replace(/[^A-Za-z0-9._-]/g, "-")
    .slice(0, 80);
  const path = `${staff.restaurantId}/${expenseId.data}/${safeName || "attachment"}`;
  const uploaded = await putObject({
    bucket: "expense-attachments",
    key: path,
    body: new Uint8Array(await input.file.arrayBuffer()),
    contentType: input.file.type,
    overwrite: true,
  });
  if (uploaded.error) {
    return { error: uploaded.error };
  }
  const db = await createClient();
  const { error } = await db
    .schema("app")
    .rpc("attach_expense", { p_expense_id: expenseId.data, p_path: path });
  return { error: failure(error) };
}
