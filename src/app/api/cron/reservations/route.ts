import { NextResponse } from "next/server";

import { adminRpc } from "@/lib/db/admin";
import { isCronAuthorized } from "@/lib/reports/schema";

/**
 * Releases tables held by reservations that were never seated. This used to
 * run every minute through pg_cron; Neon runs pg_cron only in the `postgres`
 * database, so Vercel Cron calls the same function instead.
 */
export async function GET(request: Request) {
  if (
    !isCronAuthorized(
      request.headers.get("authorization"),
      process.env.CRON_SECRET,
    )
  ) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }
  const { data, error } = await adminRpc("expire_stale_reservations");
  if (error) {
    return NextResponse.json({ error: error.message }, { status: 500 });
  }
  return NextResponse.json({ ok: true, released: data });
}
