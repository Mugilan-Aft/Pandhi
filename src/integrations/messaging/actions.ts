"use server";

import { z } from "zod";

import { billLinkPath } from "@/integrations/messaging/bill-link";
import { processMessageQueue } from "@/integrations/messaging/queue";
import {
  messagingAdapterFromEnv,
  whatsappPhone,
} from "@/integrations/messaging/select";
import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";

const queuedSchema = z.object({
  id: z.uuid(),
  status: z.enum(["queued", "skipped", "sent", "failed", "sending"]),
  reason: z.string().nullable().optional(),
});

const linkSchema = z.object({
  token: z.string().regex(/^[0-9a-f]{64}$/),
  expiresAt: z.string().min(1),
});

async function whatsappOn(): Promise<boolean> {
  const db = await createClient();
  const flag = await db
    .from("feature_flags")
    .select("enabled")
    .eq("key", "whatsapp")
    .maybeSingle();
  return flag.data?.enabled === true;
}

export async function sendBillOnWhatsApp(billId: string) {
  await requireStaff(["owner", "manager", "cashier"]);
  const parsed = z.uuid().safeParse(billId);
  if (!parsed.success) {
    return { error: "Choose a bill." };
  }
  if (!(await whatsappOn())) {
    return { error: "WhatsApp is off." };
  }
  const secret = process.env.BILL_LINK_SECRET;
  const origin = process.env.BILL_LINK_ORIGIN?.replace(/\/$/, "");
  if (!secret || secret.length < 16 || !origin || !messagingAdapterFromEnv()) {
    return { error: "WhatsApp is not configured." };
  }
  const db = await createClient();
  const bill = await db
    .from("bills")
    .select("id, bill_no, customer_id")
    .eq("id", parsed.data)
    .maybeSingle();
  if (bill.error || !bill.data?.customer_id) {
    return { error: "This bill has no customer." };
  }
  const customer = await db
    .from("customers")
    .select("phone")
    .eq("id", bill.data.customer_id)
    .maybeSingle();
  if (customer.error || !customer.data?.phone) {
    return { error: "This bill has no customer." };
  }
  const link = await db.schema("app").rpc("create_bill_link", {
    p_bill_id: bill.data.id,
  });
  const minted = linkSchema.safeParse(link.data);
  if (link.error || !minted.success) {
    return {
      error: link.error?.message ?? "The bill link could not be created.",
    };
  }
  const url = `${origin}${billLinkPath(minted.data.token, minted.data.expiresAt, secret)}`;
  const queued = await db.schema("app").rpc("enqueue_message", {
    p_kind: "ebill",
    p_template_id: process.env.WHATSAPP_TEMPLATE_EBILL || "ebill",
    p_to: whatsappPhone(customer.data.phone),
    p_params: { url, bill_no: bill.data.bill_no },
    p_bill_id: bill.data.id,
    p_customer_id: bill.data.customer_id,
  });
  const row = queuedSchema.safeParse(queued.data);
  if (queued.error || !row.success) {
    return { error: queued.error?.message ?? "The bill could not be queued." };
  }
  if (row.data.status === "skipped") {
    return {
      error:
        row.data.reason ?? "This customer has not agreed to service messages.",
    };
  }
  await processMessageQueue();
  return { error: null };
}
