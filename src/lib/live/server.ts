import "server-only";

import { createRealtime, rawSql } from "@neon/realtime/server";

import { getPool } from "@/lib/db/pool";
import type { LiveTickRow, LiveTopic } from "@/lib/live/topics";

const NIL_UUID = "00000000-0000-0000-0000-000000000000";

type RealtimeServer = ReturnType<typeof createRealtime>;

let realtime: RealtimeServer | null = null;

function databaseName(): string {
  const url = process.env.DATABASE_URL;
  if (!url) {
    return "neondb";
  }
  try {
    return new URL(url).pathname.replace(/^\//, "") || "neondb";
  } catch {
    return "neondb";
  }
}

function server(): RealtimeServer {
  if (!realtime) {
    const secret = process.env.NEON_REALTIME_SECRET;
    if (!secret) {
      throw new Error(
        "Missing or invalid environment: NEON_REALTIME_SECRET. Copy .env.example to .env.local and set every value.",
      );
    }
    realtime = createRealtime({ secret, db: databaseName() });
  }
  return realtime;
}

const TICK_SQL =
  "SELECT version::text AS version FROM public.live_ticks WHERE restaurant_id = $1::uuid AND topic = $2 AND scope = $3::uuid";

function tickParams(topic: LiveTopic, restaurantId: string, userId: string) {
  return [restaurantId, topic, topic === "notices" ? userId : NIL_UUID];
}

/**
 * The same change counter, read once. Browsers that cannot hold the
 * websocket (a till whose DNS is broken) poll this instead.
 */
export async function readLiveTick(
  topic: LiveTopic,
  restaurantId: string,
  userId: string,
): Promise<string> {
  const { rows } = await getPool().query<LiveTickRow>(
    TICK_SQL,
    tickParams(topic, restaurantId, userId),
  );
  return rows[0]?.version ?? "0";
}

/**
 * Seals the change counter for one topic. The caller has already checked the
 * staff session; the restaurant and user come from that session, never from
 * the request body. A sealed query is a short-lived bearer capability.
 */
export function sealLiveTick(
  topic: LiveTopic,
  restaurantId: string,
  userId: string,
) {
  return server().seal({
    query: rawSql<LiveTickRow>(
      TICK_SQL,
      tickParams(topic, restaurantId, userId),
    ),
  });
}
