import { connection, NextResponse } from "next/server";

import { getSchemaCheck } from "@/lib/schema-status";

/**
 * The database schema version and the one this build needs, for the desktop
 * shell's update check (docs/desktop-updates.md). Two integers, no session:
 * the shell asks before anyone signs in. `schema` is null when the database
 * could not be reached.
 */
export async function GET(): Promise<Response> {
  await connection();
  const check = await getSchemaCheck();
  return NextResponse.json(
    { schema: check.live, required: check.required },
    { headers: { "cache-control": "no-store" } },
  );
}
