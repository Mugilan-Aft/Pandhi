"use server";

import { requireStaff } from "@/lib/auth/dal";
import { createClient } from "@/lib/db/server";

export async function markNotificationRead(notificationId: string) {
  await requireStaff(["owner", "manager", "cashier"]);
  const db = await createClient();
  const { error } = await db.schema("app").rpc("mark_notification_read", {
    p_notification_id: notificationId,
  });
  return { error: error ? error.message : null };
}
