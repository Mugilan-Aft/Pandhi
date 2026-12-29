"use server";

import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import { toLinePayload } from "@/lib/billing/schema";
import {
  createCustomerSchema,
  customerCardSchema,
  normalizeIndianMobile,
  searchCustomersSchema,
} from "@/lib/customers/schema";
import { dispatchBillNotices } from "@/lib/notifications/adapter";
import { readPrintState } from "@/lib/pos/print-before-pay";
import {
  decideDiscountSchema,
  findCustomerSchema,
  paymentRemainderSchema,
  requestDiscountSchema,
  placeRegisterSchema,
  receiptDetailSchema,
  receiptSchema,
  tenderResultSchema,
  type Receipt,
} from "@/lib/pos/schema";
import { logoUrl } from "@/lib/restaurant/logo";
import { createClient } from "@/lib/db/server";

export type { Receipt };

const orderRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
] as const satisfies readonly StaffRole[];

function failure(error: { message: string } | null): string | null {
  return error ? error.message : null;
}

async function client() {
  await requireStaff(orderRoles);
  return createClient();
}

export async function placeRegister(input: unknown) {
  const db = await client();
  const parsed = placeRegisterSchema.safeParse(input);
  if (!parsed.success) {
    return { bill: null, error: "Check the order and try again." };
  }
  const { data, error } = await db.schema("app").rpc("place_register", {
    p_table_id: parsed.data.tableId as string,
    p_order_type: parsed.data.orderType,
    p_lines: toLinePayload(parsed.data.lines),
    p_customer_id: parsed.data.customerId as string,
    p_terminal_id: parsed.data.terminalId as string,
    p_discount_ids: parsed.data.discountIds,
    p_notes: parsed.data.lines.map((line) => line.note ?? ""),
    p_order_note: parsed.data.orderNote,
    p_floor_id: (parsed.data.floorId ?? undefined) as string | undefined,
    p_service_area: (parsed.data.serviceArea ?? undefined) as
      string | undefined,
  });
  return { bill: data, error: failure(error) };
}

/** A cashier asks for a discount marked for approval. */
export async function requestDiscount(input: unknown) {
  await requireStaff(["cashier"]);
  const parsed = requestDiscountSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Say why, in at least 3 letters." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("request_discount", {
    p_rule_id: parsed.data.ruleId,
    p_order_ref: parsed.data.orderRef,
    p_subtotal_paise: parsed.data.subtotalPaise,
    p_reason: parsed.data.reason,
  });
  if (!error) {
    await dispatchBillNotices(data);
  }
  return { error: failure(error) };
}

/** An owner or manager answers it, from their own sign-in. */
export async function decideDiscount(input: unknown) {
  await requireStaff(["owner", "manager"]);
  const parsed = decideDiscountSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a request." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("decide_discount", {
    p_request_id: parsed.data.requestId,
    p_approve: parsed.data.approve,
  });
  return { error: failure(error) };
}

export async function paymentRemainder(duePaise: number, amounts: number[]) {
  const db = await client();
  const parsed = paymentRemainderSchema.safeParse({ duePaise, amounts });
  if (!parsed.success) {
    return { remainder: null, error: "Check the payments." };
  }
  const { data, error } = await db.schema("app").rpc("payment_remainder", {
    p_due_paise: parsed.data.duePaise,
    p_amounts: parsed.data.amounts,
  });
  return { remainder: data, error: failure(error) };
}

export async function attachOpenBillCustomer(input: unknown) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z
    .object({ billId: z.uuid(), customerId: z.uuid() })
    .strict()
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Choose an existing customer." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("attach_customer_to_open_bill", {
    p_bill_id: parsed.data.billId,
    p_customer_id: parsed.data.customerId,
  });
  return { error: failure(error) };
}

export async function tenderResult(duePaise: number, tenderedPaise: number) {
  const db = await client();
  const parsed = tenderResultSchema.safeParse({ duePaise, tenderedPaise });
  if (!parsed.success) {
    return {
      changePaise: null,
      shortPaise: null,
      error: "Check the cash tendered.",
    };
  }
  const { data, error } = await db.schema("app").rpc("tender_result", {
    p_due_paise: parsed.data.duePaise,
    p_tendered_paise: parsed.data.tenderedPaise,
  });
  const change =
    data && typeof data === "object" && "change_paise" in data
      ? Number(data.change_paise)
      : null;
  const short =
    data && typeof data === "object" && "short_paise" in data
      ? Number(data.short_paise)
      : null;
  return { changePaise: change, shortPaise: short, error: failure(error) };
}

export async function findCustomer(phone: string, name: string) {
  const db = await client();
  const parsed = findCustomerSchema.safeParse({ phone, name });
  if (!parsed.success) {
    return { customer: null, error: "Enter a phone number." };
  }
  const { data, error } = await db
    .schema("app")
    .rpc("find_or_create_customer", {
      p_phone: parsed.data.phone,
      p_name: parsed.data.name,
    });
  const record =
    data && typeof data === "object" && "created" in data
      ? Object.fromEntries(
          Object.entries(data).filter(([key]) => key !== "created"),
        )
      : data;
  const customer = customerCardSchema.safeParse(record);
  return {
    customer: customer.success ? customer.data : null,
    error: error
      ? error.message
      : customer.success
        ? null
        : "Customer was not found.",
  };
}

/** Read-only customer search by name or phone digits for POS lookup. */
export async function searchCustomers(query: string) {
  const db = await client();
  const parsed = searchCustomersSchema.safeParse({ query });
  if (!parsed.success) {
    return { customers: [], error: "Check the search query." };
  }
  if (parsed.data.query.length === 0) {
    return { customers: [], error: null };
  }
  const { data, error } = await db.schema("app").rpc("search_customers", {
    p_query: parsed.data.query,
  });
  if (error) {
    return { customers: [], error: error.message };
  }
  const matches = z.array(customerCardSchema).safeParse(data);
  if (!matches.success) {
    return { customers: [], error: "Matching customers could not be read." };
  }
  return { customers: matches.data, error: null };
}

/** Creates a customer after validating a 10-digit Indian mobile and checking for duplicates. */
export async function createCustomer(input: unknown) {
  const db = await client();
  const parsed = createCustomerSchema.safeParse(input);
  if (!parsed.success) {
    return {
      customer: null,
      duplicate: null,
      error: "Enter customer name and a 10-digit Indian mobile number.",
    };
  }
  const mobile = normalizeIndianMobile(parsed.data.phone);
  if (!mobile) {
    return {
      customer: null,
      duplicate: null,
      error: "Enter a valid 10-digit Indian mobile number.",
    };
  }
  const existing = await db
    .schema("app")
    .rpc("search_customers", { p_query: mobile });
  if (existing.error) {
    return {
      customer: null,
      duplicate: null,
      error: existing.error.message,
    };
  }
  const matches = z.array(customerCardSchema).safeParse(existing.data);
  const duplicate = matches.success
    ? (matches.data.find((person) => person.phone === mobile) ?? null)
    : null;
  if (duplicate) {
    return {
      customer: null,
      duplicate,
      error: `A customer with phone ${mobile} already exists (${duplicate.name}).`,
    };
  }
  const { data, error } = await db
    .schema("app")
    .rpc("find_or_create_customer", {
      p_phone: mobile,
      p_name: parsed.data.name,
    });
  const record =
    data && typeof data === "object" && "created" in data
      ? Object.fromEntries(
          Object.entries(data).filter(([key]) => key !== "created"),
        )
      : data;
  const customer = customerCardSchema.safeParse(record);
  return {
    customer: customer.success ? customer.data : null,
    duplicate: null,
    error: error
      ? error.message
      : customer.success
        ? null
        : "Customer could not be created.",
  };
}

export async function holdOrder(input: unknown) {
  const db = await client();
  const parsed = placeRegisterSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Add an item before holding." };
  }
  const { error } = await db.schema("app").rpc("hold_order", {
    p_order_type: parsed.data.orderType,
    p_table_id: parsed.data.tableId as string,
    p_customer_id: parsed.data.customerId as string,
    p_terminal_id: parsed.data.terminalId as string,
    p_lines: parsed.data.lines.map((line) => ({
      variant_id: line.variantId,
      addon_ids: line.addonIds,
      qty: line.qty,
      note: line.note ?? "",
    })),
    p_discount_ids: parsed.data.discountIds,
    p_note: parsed.data.orderNote,
  });
  return { error: failure(error) };
}

export async function listHeld() {
  const db = await client();
  const { data, error } = await db.schema("app").rpc("list_held_orders");
  return { held: data, error: failure(error) };
}

export async function recallHeld(id: string) {
  const db = await client();
  const parsed = z.uuid().safeParse(id);
  if (!parsed.success) {
    return { held: null, error: "Choose a held order." };
  }
  const { data, error } = await db.schema("app").rpc("recall_held_order", {
    p_id: parsed.data,
  });
  return { held: data, error: failure(error) };
}

/** What printing still asks of an order: one bill, or one for each counter. */
export async function loadPrintState(billIds: string[]) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z.array(z.uuid()).min(1).max(20).safeParse(billIds);
  if (!parsed.success) {
    return { state: null, error: "Bill was not found." };
  }
  const db = await createClient();
  const [printed, revisions] = await Promise.all([
    db.schema("app").rpc("bill_print_state", { p_bill_ids: parsed.data }),
    db.from("bills").select("id, revision_no").in("id", parsed.data),
  ]);
  const state = readPrintState(printed.data);
  // Read here, not in bill_print_state: older tills check its answer strictly.
  const revision = new Map(
    (revisions.data ?? []).map((row) => [row.id, row.revision_no]),
  );
  return {
    state: state
      ? {
          ...state,
          bills: state.bills.map((bill) => ({
            ...bill,
            revisionNo: revision.get(bill.id),
          })),
        }
      : null,
    error: failure(printed.error ?? revisions.error),
  };
}

/** Logs one bill sent to the printer, with the total on that paper. */
export async function recordBillPrint(input: {
  billId: string;
  totalPaise: number;
  printed: boolean;
}) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z
    .object({
      billId: z.uuid(),
      totalPaise: z.number().int(),
      printed: z.boolean(),
    })
    .strict()
    .safeParse(input);
  if (!parsed.success) {
    return { error: "Bill was not found." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("record_bill_print", {
    p_bill_id: parsed.data.billId,
    p_total_paise: parsed.data.totalPaise,
    p_printed: parsed.data.printed,
  });
  return { error: failure(error) };
}

export async function loadReceipt(billId: string) {
  const db = await client();
  const parsed = z.uuid().safeParse(billId);
  if (!parsed.success) {
    return { receipt: null, error: "Bill was not found." };
  }
  const { data: bill, error } = await db
    .from("bills")
    .select(
      "id, bill_no, revision_no, note, order_type, table_id, floor_id, service_area, customer_id, subtotal_paise, discount_paise, round_off_paise, total_paise, tax_breakup, restaurant_id, created_at",
    )
    .eq("id", parsed.data)
    .maybeSingle();
  if (error || !bill) {
    return { receipt: null, error: error?.message ?? "Bill was not found." };
  }
  const [lines, payments, restaurant, table, stations, items, ledger, detail] =
    await Promise.all([
      db
        .from("bill_lines")
        .select(
          "kind, item_name, variant_name, qty, note, line_total_paise, menu_item_id, sort_order",
        )
        .eq("bill_id", bill.id)
        .order("sort_order"),
      db
        .from("payments")
        .select("id, method, amount_paise, provider_payment_id")
        .eq("bill_id", bill.id),
      db
        .from("restaurants")
        .select(
          "name, legal_name, address, phone, gstin, fssai_no, bill_footer, timezone, logo_path, print_logo, receipt_cols",
        )
        .eq("id", bill.restaurant_id)
        .maybeSingle(),
      bill.table_id
        ? db
            .from("dining_tables")
            .select("name")
            .eq("id", bill.table_id)
            .maybeSingle()
        : bill.floor_id
          ? db
              .from("floors")
              .select("name")
              .eq("id", bill.floor_id)
              .maybeSingle()
          : Promise.resolve({ data: null, error: null }),
      db.from("stations").select("id, name"),
      db.from("menu_items").select("id, station_id"),
      bill.customer_id
        ? db
            .from("loyalty_ledger")
            .select("bill_id, kind, points")
            .eq("customer_id", bill.customer_id)
        : Promise.resolve({ data: [], error: null }),
      db.schema("app").rpc("bill_receipt_detail", { p_bill_id: bill.id }),
    ]);
  const printed = receiptDetailSchema.safeParse(detail.data);
  if (detail.error || !printed.success) {
    return {
      receipt: null,
      error: detail.error?.message ?? "The stored bill could not be read.",
    };
  }
  const stationName = new Map(
    (stations.data ?? []).map((station) => [station.id, station.name]),
  );
  const itemStation = new Map(
    (items.data ?? []).map((item) => [
      item.id,
      item.station_id ? (stationName.get(item.station_id) ?? null) : null,
    ]),
  );
  const tax =
    bill.tax_breakup && typeof bill.tax_breakup === "object"
      ? (bill.tax_breakup as Record<string, unknown>)
      : {};
  const loyalty = bill.customer_id
    ? {
        earnedPoints: (ledger.data ?? []).reduce(
          (total, entry) =>
            entry.bill_id === bill.id && entry.kind === "earn"
              ? total + Math.max(0, entry.points)
              : total,
          0,
        ),
        balancePoints: (ledger.data ?? []).reduce(
          (total, entry) => total + entry.points,
          0,
        ),
      }
    : null;
  const receipt = receiptSchema.safeParse({
    restaurantName: restaurant.data?.name ?? "Restaurant",
    logoUrl: restaurant.data?.print_logo
      ? logoUrl(
          restaurant.data.logo_path,
          process.env.NEXT_PUBLIC_SUPABASE_URL
            ? `${process.env.NEXT_PUBLIC_SUPABASE_URL.replace(/\/$/, "")}/storage/v1/object/public`
            : "",
        )
      : null,
    legalName: restaurant.data?.legal_name ?? null,
    address: restaurant.data?.address ?? null,
    gstin: restaurant.data?.gstin ?? null,
    fssai: restaurant.data?.fssai_no ?? null,
    billId: bill.id,
    billNo: bill.bill_no,
    revisionNo: bill.revision_no,
    note: bill.note,
    tableName: bill.table_id ? (table.data?.name ?? null) : null,
    // A Non-AC bill has no table: the receipt says "Non-AC".
    roomName:
      bill.service_area === "non_ac"
        ? "Non-AC"
        : bill.table_id
          ? null
          : (table.data?.name ?? null),
    serviceArea:
      bill.service_area === "ac" || bill.service_area === "non_ac"
        ? bill.service_area
        : null,
    orderType: bill.order_type,
    subtotalPaise: bill.subtotal_paise,
    discountPaise: bill.discount_paise,
    roundOffPaise: bill.round_off_paise,
    totalPaise: bill.total_paise,
    taxablePaise: Number(tax.taxable_paise ?? 0),
    cgstPaise: Number(tax.cgst_paise ?? 0),
    sgstPaise: Number(tax.sgst_paise ?? 0),
    igstPaise: Number(tax.igst_paise ?? 0),
    lines: (lines.data ?? []).map((line) => ({
      kind: line.kind,
      itemName: line.item_name,
      variantName: line.variant_name,
      qty: line.qty,
      note: line.note,
      lineTotalPaise: line.line_total_paise,
      stationName: line.menu_item_id
        ? (itemStation.get(line.menu_item_id) ?? null)
        : null,
    })),
    payments: (payments.data ?? []).map((payment) => ({
      id: payment.id,
      method: payment.method,
      amountPaise: payment.amount_paise,
      providerPaymentId: payment.provider_payment_id,
    })),
    phone: restaurant.data?.phone ?? null,
    billFooter: restaurant.data?.bill_footer ?? null,
    timeZone: restaurant.data?.timezone ?? "Asia/Kolkata",
    settledAt: printed.data.settled_at ?? bill.created_at,
    cashierName: printed.data.cashier_name,
    customerName: printed.data.customer_name,
    customerPhone: printed.data.customer_phone,
    servicePaise: Number(tax.service_paise ?? 0),
    packagingPaise: Number(tax.packaging_paise ?? 0),
    items: printed.data.lines.map((line) => ({
      itemName: line.item_name,
      variantName: line.variant_name,
      addons: line.addons,
      note: line.note,
      qty: line.qty,
      taxRateBp: line.tax_rate_bp,
      ratePaise: line.rate_paise,
      amountPaise: line.amount_paise,
    })),
    loyalty,
    receiptCols: restaurant.data?.receipt_cols ?? 48,
  });
  if (!receipt.success) {
    return { receipt: null, error: "The stored bill could not be read." };
  }
  return { receipt: receipt.data, error: null };
}
