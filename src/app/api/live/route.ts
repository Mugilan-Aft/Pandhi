import { NextResponse } from "next/server";

import { currentStaff } from "@/lib/auth/dal";
import { readLiveTick } from "@/lib/live/server";
import { isLiveTopic } from "@/lib/live/topics";

/** The change counter for one topic, for polling fallback. */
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
