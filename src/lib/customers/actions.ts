"use server";

import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";
import { requireStaff } from "@/lib/auth/dal";
import {
  adjustLoyaltyPointsSchema,
  confirmCustomerCodeSchema,
  customerCardSchema,
  customerDirectorySchema,
  customerProfileSchema,
  deleteCustomerDataSchema,
  deleteMistakenCustomerSchema,
  enrolCustomerSchema,
  issuedCodeSchema,
  loyaltyProgramSchema,
  membershipTierSchema,
  mergeCustomersSchema,
  pointsEntrySchema,
  type CustomerCard,
  type CustomerDirectory,
} from "@/lib/customers/schema";
import { processMessageQueue } from "@/integrations/messaging/queue";
import {
  messagingAdapterFromEnv,
  whatsappPhone,
} from "@/integrations/messaging/select";
import {
  deliverOtp,
  hasMessagingAdapter,
  verificationMessage,
} from "@/lib/messaging/adapter";
import { adminRpc } from "@/lib/db/admin";
import { createClient } from "@/lib/db/server";

const deskRoles = ["owner", "manager"] as const satisfies readonly StaffRole[];
const registerRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
] as const satisfies readonly StaffRole[];

function failure(error: { message: string } | null) {
  return error ? error.message : null;
}

function readCard(value: unknown): CustomerCard | null {
  if (value && typeof value === "object" && "created" in value) {
    const rest = { ...value };
    delete rest.created;
    const parsed = customerCardSchema.safeParse(rest);
    return parsed.success ? parsed.data : null;
  }
  const parsed = customerCardSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export async function loadCustomers(): Promise<
  { directory: CustomerDirectory; error: null } | { error: string }
> {
  await requireStaff(deskRoles);
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("customer_directory");
  if (error) {
    return { error: error.message };
  }
  const directory = customerDirectorySchema.safeParse(data);
  if (!directory.success) {
    return { error: "The customer list could not be read." };
  }
  return { directory: directory.data, error: null };
}

/** One customer's points ledger, newest first (RLS limits it to staff). */
export async function loadPointsHistory(customerId: string) {
  await requireStaff(deskRoles);
  if (!z.uuid().safeParse(customerId).success) {
    return { entries: [], error: "Choose a customer." };
  }
  const db = await createClient();
  const { data, error } = await db
    .from("loyalty_ledger")
    .select("id, kind, points, reason, business_date, bills(bill_no)")
    .eq("customer_id", customerId)
    .order("created_at", { ascending: false })
    .limit(100);
  if (error) {
    return { entries: [], error: error.message };
  }
  const entries = z.array(pointsEntrySchema).safeParse(
    data.map((row) => ({
      id: row.id,
      kind: row.kind,
      points: row.points,
      reason: row.reason,
      businessDate: row.business_date,
      billNo: row.bills?.bill_no ?? null,
    })),
  );
  return entries.success
    ? { entries: entries.data, error: null }
    : { entries: [], error: "The points history could not be read." };
}

export async function saveCustomerProfile(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = customerProfileSchema.safeParse(input);
  if (!parsed.success) {
    return { customer: null, error: "Check the customer details." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_customer_profile", {
    p_customer_id: parsed.data.customerId,
    p_name: parsed.data.name,
    p_phone: parsed.data.phone,
    p_birthday: parsed.data.birthday,
    p_anniversary: parsed.data.anniversary,
    p_service_messages: parsed.data.serviceMessages,
    p_service_method: "staff_register",
    p_marketing: parsed.data.marketing,
    p_marketing_method: "staff_register",
    p_notes: parsed.data.notes,
  });
  return { customer: readCard(data), error: failure(error) };
}

export async function saveLoyaltyProgram(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = loyaltyProgramSchema.safeParse(input);
  if (!parsed.success) {
    return { directory: null, error: "Check the loyalty program." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_loyalty_program", {
    p_earn_spend_paise: parsed.data.earnSpendPaise,
    p_redeem_value_paise: parsed.data.redeemValuePaise,
    p_expiry_days: parsed.data.expiryDays as number,
    p_active: parsed.data.active,
  });
  const directory = customerDirectorySchema.safeParse(data);
  return {
    directory: directory.success ? directory.data : null,
    error: failure(error),
  };
}

export async function saveMembershipTier(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = membershipTierSchema.safeParse(input);
  if (!parsed.success) {
    return { directory: null, error: "Check the membership tier." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_membership_tier", {
    p_tier_id: parsed.data.tierId as string,
    p_name: parsed.data.name,
    p_rank: parsed.data.rank,
    p_percent: parsed.data.percent,
    p_cap_paise: parsed.data.capPaise,
    p_perks: parsed.data.perks,
    p_min_lifetime_spend_paise: parsed.data.minLifetimeSpendPaise as number,
    p_validity_days: parsed.data.validityDays as number,
    p_active: parsed.data.active,
  });
  const directory = customerDirectorySchema.safeParse(data);
  return {
    directory: directory.success ? directory.data : null,
    error: failure(error),
  };
}

export async function enrolCustomer(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = enrolCustomerSchema.safeParse(input);
  if (!parsed.success) {
    return { customer: null, error: "Check the membership dates." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("enrol_customer", {
    p_customer_id: parsed.data.customerId,
    p_tier_id: parsed.data.tierId,
    p_valid_from: parsed.data.validFrom,
    p_valid_until: parsed.data.validUntil as string,
  });
  return { customer: readCard(data), error: failure(error) };
}

export async function adjustLoyaltyPoints(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = adjustLoyaltyPointsSchema.safeParse(input);
  if (!parsed.success || parsed.data.points === 0) {
    return { customer: null, error: "Enter a points adjustment and a reason." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("adjust_loyalty_points", {
    p_customer_id: parsed.data.customerId,
    p_points: parsed.data.points,
    p_reason: parsed.data.reason,
  });
  return { customer: readCard(data), error: failure(error) };
}

export async function exportCustomer(customerId: string) {
  await requireStaff(["owner"]);
  const parsed = z.uuid().safeParse(customerId);
  if (!parsed.success) {
    return { export: null, error: "Choose a customer." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("export_customer", {
    p_customer_id: parsed.data,
  });
  return { export: data, error: failure(error) };
}

export async function deleteCustomerData(customerId: string, phone: string) {
  await requireStaff(["owner"]);
  const parsed = deleteCustomerDataSchema.safeParse({ customerId, phone });
  if (!parsed.success) {
    return { error: "Type the customer phone to confirm." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("delete_customer_data", {
    p_customer_id: parsed.data.customerId,
    p_phone: parsed.data.phone,
  });
  return { error: failure(error) };
}

/** Merges a duplicate/mistaken customer into a target customer (owner or manager). */
export async function mergeCustomers(input: unknown) {
  await requireStaff(deskRoles);
  const parsed = mergeCustomersSchema.safeParse(input);
  if (!parsed.success || parsed.data.sourceId === parsed.data.targetId) {
    return {
      customer: null,
      error: "Choose two different customers to merge.",
    };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("merge_customers", {
    p_source_id: parsed.data.sourceId,
    p_target_id: parsed.data.targetId,
  });
  return { customer: readCard(data), error: failure(error) };
}

/** Deletes a customer created by mistake when they have no bills or loyalty history (owner or manager). */
export async function deleteMistakenCustomer(customerId: string) {
  await requireStaff(deskRoles);
  const parsed = deleteMistakenCustomerSchema.safeParse({ customerId });
  if (!parsed.success) {
    return { error: "Choose a customer." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("delete_customer", {
    p_customer_id: parsed.data.customerId,
  });
  return { error: failure(error) };
}

export async function sendCustomerCode(customerId: string) {
  const staff = await requireStaff(registerRoles);
  const parsed = z.uuid().safeParse(customerId);
  if (!parsed.success) {
    return { error: "Choose a customer." };
  }
  const db = await createClient();
  const whatsapp = await db
    .from("feature_flags")
    .select("enabled")
    .eq("key", "whatsapp")
    .maybeSingle();
  const whatsappReady =
    whatsapp.data?.enabled === true && messagingAdapterFromEnv() !== null;
  if (!whatsappReady && !hasMessagingAdapter()) {
    return { error: "Messaging is not configured." };
  }
  const opened = await db.schema("app").rpc("open_phone_challenge", {
    p_customer_id: parsed.data,
  });
  if (opened.error || !opened.data || typeof opened.data !== "object") {
    return { error: opened.error?.message ?? "The code could not be sent." };
  }
  const challengeId =
    "challengeId" in opened.data && typeof opened.data.challengeId === "string"
      ? opened.data.challengeId
      : null;
  if (!challengeId) {
    return { error: "The code could not be sent." };
  }
  const issued = await adminRpc("issue_phone_code", {
    p_challenge_id: challengeId,
  });
  const code = issuedCodeSchema.safeParse(issued.data);
  if (
    issued.error ||
    !code.success ||
    code.data.restaurantId !== staff.restaurantId
  ) {
    return { error: "The code could not be sent." };
  }
  if (whatsappReady) {
    const queued = await db.schema("app").rpc("enqueue_message", {
      p_kind: "otp",
      p_template_id: process.env.WHATSAPP_TEMPLATE_OTP || "otp",
      p_to: whatsappPhone(code.data.phone),
      p_params: { code: code.data.code },
      p_bill_id: null as unknown as string,
      p_customer_id: parsed.data,
    });
    const status =
      queued.data &&
      typeof queued.data === "object" &&
      "status" in queued.data &&
      typeof queued.data.status === "string"
        ? queued.data.status
        : null;
    if (queued.error || status !== "queued") {
      return { error: "The code could not be sent." };
    }
    try {
      await processMessageQueue();
    } catch {
      return { error: "The code could not be sent." };
    }
    return { error: null };
  }
  try {
    await deliverOtp({
      restaurantId: staff.restaurantId,
      phone: code.data.phone,
      body: verificationMessage(code.data.code),
    });
  } catch {
    return { error: "The code could not be sent." };
  }
  return { error: null };
}

export async function confirmCustomerCode(customerId: string, code: string) {
  await requireStaff(registerRoles);
  const parsed = confirmCustomerCodeSchema.safeParse({ customerId, code });
  if (!parsed.success) {
    return { customer: null, error: "Enter the 6-digit code." };
  }
  const db = await createClient();
  const { data, error } = await db
    .schema("app")
    .rpc("confirm_phone_challenge", {
      p_customer_id: parsed.data.customerId,
      p_code: parsed.data.code,
    });
  if (error) {
    return { customer: null, error: error.message };
  }
  if (
    data &&
    typeof data === "object" &&
    "error" in data &&
    typeof data.error === "string"
  ) {
    return { customer: null, error: data.error };
  }
  return { customer: readCard(data), error: null };
}
