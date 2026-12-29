import { NextResponse } from "next/server";

import { currentStaff } from "@/lib/auth/dal";
import { readLiveTick, sealLiveTick } from "@/lib/live/server";
import { isLiveTopic } from "@/lib/live/topics";

/** The change counter for one topic, for browsers without the websocket. */
export async function GET(request: Request) {
  const staff = await currentStaff();
  if (!staff) {
    return NextResponse.json({ error: "Sign in again." }, { status: 401 });
  }
  const topic = new URL(request.url).searchParams.get("topic");
  if (!isLiveTopic(topic)) {
    return NextResponse.json({ error: "Unknown topic." }, { status: 400 });
  }
  return NextResponse.json(
    { version: await readLiveTick(topic, staff.restaurantId, staff.userId) },
    { headers: { "cache-control": "no-store" } },
  );
}

/**
 * Returns a sealed Neon Realtime query for one change signal. Renewals come
 * here too (a Route Handler, because server actions run one at a time).
 */
export async function POST(request: Request) {
  const staff = await currentStaff();
  if (!staff) {
    return NextResponse.json({ error: "Sign in again." }, { status: 401 });
  }
  const body: unknown = await request.json().catch(() => null);
  const topic =
    body && typeof body === "object" && "topic" in body ? body.topic : null;
  if (!isLiveTopic(topic)) {
    return NextResponse.json({ error: "Unknown topic." }, { status: 400 });
  }
  const sealed = await sealLiveTick(topic, staff.restaurantId, staff.userId);
  return NextResponse.json(sealed, {
    headers: { "cache-control": "no-store" },
  });
}
