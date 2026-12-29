import { NextResponse } from "next/server";

import { dispatchBillNotices } from "@/lib/notifications/adapter";
import { isCronAuthorized } from "@/lib/reports/schema";
import { adminRpc } from "@/lib/db/admin";

export async function GET(request: Request) {
  if (
    !isCronAuthorized(
      request.headers.get("authorization"),
      process.env.CRON_SECRET,
    )
  ) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }
  const { data, error } = await adminRpc("send_daily_sales_summaries");
  if (error) {
    return NextResponse.json({ error: error.message }, { status: 500 });
  }
  await dispatchBillNotices(data);
  return NextResponse.json({ ok: true });
}
