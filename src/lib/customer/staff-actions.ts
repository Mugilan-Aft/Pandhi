"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";

const floorRoles = ["owner", "manager", "cashier", "captain"] as const;

export async function acceptCustomerOrder(orderId: string) {
  await requireStaff(floorRoles);
  const parsed = z.uuid().safeParse(orderId);
  if (!parsed.success) {
    return { error: "That order is not waiting." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("accept_customer_order", {
    p_order_id: parsed.data,
  });
  return {
    error: error ? "That order could not be accepted." : null,
  };
}

export async function acknowledgeServiceRequest(requestId: string) {
  await requireStaff(floorRoles);
  const parsed = z.uuid().safeParse(requestId);
  if (!parsed.success) {
    return { error: "That request is not open." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("acknowledge_service_request", {
    p_id: parsed.data,
  });
  return {
    error: error ? "That request could not be acknowledged." : null,
  };
}

export async function completeServiceRequest(requestId: string) {
  await requireStaff(floorRoles);
  const parsed = z.uuid().safeParse(requestId);
  if (!parsed.success) {
    return { error: "That request is not open." };
  }
  const db = await createClient();
  const { error } = await db.schema("app").rpc("complete_service_request", {
    p_id: parsed.data,
  });
  return {
    error: error ? "That request could not be closed." : null,
  };
}
