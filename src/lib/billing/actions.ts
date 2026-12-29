"use server";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import {
  addItemsSchema,
  approveBillSchema,
  billActionSchema,
  billRequestSchema,
  placeOrderSchema,
  previewBillSchema,
  settleBillSchema,
  toLinePayload,
  toPaymentPayload,
} from "@/lib/billing/schema";
import { dispatchBillNotices } from "@/lib/notifications/adapter";
import { createClient } from "@/lib/db/server";

const orderRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
] as const satisfies readonly StaffRole[];
const settleRoles = [
  "owner",
  "manager",
  "cashier",
] as const satisfies readonly StaffRole[];

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

export async function previewBill(input: unknown) {
  await requireStaff(orderRoles);
  const parsed = previewBillSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the items and try again." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("preview_bill", {
    p_lines: toLinePayload(parsed.data.lines),
    p_order_type: parsed.data.orderType,
    p_discount_ids: parsed.data.discountIds,
    p_customer_id: parsed.data.customerId ?? undefined,
    p_floor_id: parsed.data.floorId ?? undefined,
  });
  return { quote: data, error: failure(error) };
}

export async function placeOrder(input: unknown) {
  await requireStaff(orderRoles);
  const parsed = placeOrderSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the order and try again." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("place_order", {
    p_table_id: parsed.data.tableId as string,
    p_order_type: parsed.data.orderType,
    p_lines: toLinePayload(parsed.data.lines),
    p_customer_id: parsed.data.customerId as string,
    p_terminal_id: parsed.data.terminalId as string,
    p_discount_ids: parsed.data.discountIds,
  });
  return { bill: data, error: failure(error) };
}

export async function addItems(input: unknown) {
  await requireStaff(orderRoles);
  const parsed = addItemsSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the items and try again." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("add_items", {
    p_bill_id: parsed.data.billId,
    p_lines: toLinePayload(parsed.data.lines),
  });
  return { bill: data, error: failure(error) };
}

export async function settleBill(input: unknown) {
  await requireStaff(settleRoles);
  const parsed = settleBillSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Check the payments and try again." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("settle_bill", {
    p_bill_id: parsed.data.billId,
    p_payments: toPaymentPayload(parsed.data.payments),
    p_change_reason: parsed.data.changeReason,
    p_expected_revision: parsed.data.expectedRevision,
  });
  return { bill: data, error: failure(error) };
}

/** The functions keep this parameter for older tills and ignore it. */
const NO_PIN = "";

async function runBillAction(
  name: "void_bill" | "return_bill" | "reissue_bill",
  input: unknown,
) {
  await requireStaff(settleRoles);
  const parsed = billActionSchema.safeParse(input);
  if (!parsed.success) {
    return { bill: null, error: "A reason code and a note are required." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc(name, {
    p_bill_id: parsed.data.billId,
    p_reason_code: parsed.data.reasonCode,
    p_reason: parsed.data.reason,
    p_pin: NO_PIN,
  });
  if (!error) {
    await dispatchBillNotices(data);
  }
  return { bill: data, error: failure(error) };
}

export async function voidBill(input: unknown) {
  await requireStaff(["owner", "manager"]);
  return runBillAction("void_bill", input);
}

export async function returnBill(input: unknown) {
  return runBillAction("return_bill", input);
}

export async function reissueBill(input: unknown) {
  return runBillAction("reissue_bill", input);
}

export async function approveBillAction(input: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = approveBillSchema.safeParse(input);
  if (!parsed.success) {
    return { bill: null, error: "Choose a request." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("approve_bill_action", {
    p_request_id: parsed.data.requestId,
    p_pin: NO_PIN,
  });
  if (!error) {
    await dispatchBillNotices(data);
  }
  return { bill: data, error: failure(error) };
}

export async function requestBillAction(input: unknown) {
  const staff = await requireStaff(settleRoles);
  const parsed = billRequestSchema.safeParse(input);
  if (!parsed.success) {
    return { bill: null, error: "A reason code and a note are required." };
  }
  if (staff.role === "cashier" && parsed.data.action === "void") {
    return { bill: null, error: "Cashiers cannot delete bills." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("request_bill_action", {
    p_bill_id: parsed.data.billId,
    p_action: parsed.data.action,
    p_reason_code: parsed.data.reasonCode,
    p_reason: parsed.data.reason,
  });
  if (!error) {
    await dispatchBillNotices(data);
  }
  return { bill: data, error: failure(error) };
}
