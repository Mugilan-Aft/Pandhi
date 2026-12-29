import "server-only";

import { createAdminClient } from "@/lib/db/admin";
import type { LiveTickRow, LiveTopic } from "@/lib/live/topics";

const NIL_UUID = "00000000-0000-0000-0000-000000000000";

/**
 * Reads the change counter for one topic using the Supabase service-role client.
 */
export async function readLiveTick(
  topic: LiveTopic,
  restaurantId: string,
  userId: string,
): Promise<string> {
  const scope = topic === "notices" ? userId : NIL_UUID;
  const admin = createAdminClient();
  const { data } = await admin
    .from("live_ticks")
    .select("version")
    .eq("restaurant_id", restaurantId)
    .eq("topic", topic)
    .eq("scope", scope)
    .maybeSingle();
  const row = data as LiveTickRow | null;
  return row?.version !== undefined ? String(row.version) : "0";
}
