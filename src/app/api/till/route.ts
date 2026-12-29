import { cookies } from "next/headers";
import { connection, NextResponse } from "next/server";

import { offlineStaff, till, tillIsOffline } from "@/lib/offline/till";

/** Desktop till only: whether it can reach Neon, for the offline banner. */
export async function GET(): Promise<Response> {
  // Asked at run time: a build machine is never a till.
  await connection();
  if (!till()) {
    return new Response(null, { status: 404 });
  }
  const offline = await tillIsOffline();
  const recalled = offline ? await offlineStaff(await cookies()) : null;
  return NextResponse.json(
    {
      offline,
      lastSynced: recalled?.staff
        ? new Date(recalled.verifiedAt).toISOString()
        : null,
    },
    { headers: { "cache-control": "no-store" } },
  );
}
