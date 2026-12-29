import { NextResponse } from "next/server";

import { processMessageQueue } from "@/integrations/messaging/queue";
import { isCronAuthorized } from "@/lib/reports/schema";

export async function GET(request: Request) {
  if (
    !isCronAuthorized(
      request.headers.get("authorization"),
      process.env.CRON_SECRET,
    )
  ) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }
  const delivered = await processMessageQueue();
  return NextResponse.json({ ok: true, delivered });
}
