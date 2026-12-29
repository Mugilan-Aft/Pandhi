import { NextResponse } from "next/server";
import { z } from "zod";

import { currentStaff } from "@/lib/auth/dal";
import { dataProxyEnabled } from "@/lib/db/data-proxy";
import { kotQueue } from "@/lib/pos/kot-service";

const requestSchema = z.object({
  reprint: z.uuid().optional(),
  onBillPrinter: z.boolean().optional(),
});

/** Desktop till only: runs the KOT queue (docs/kitchen-printing.md). */
export async function POST(request: Request): Promise<Response> {
  if (!dataProxyEnabled()) {
    return new Response(null, { status: 404 });
  }
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return new Response(null, { status: 403 });
  }
  if (!(await currentStaff())) {
    return NextResponse.json({ error: "Sign in to print." }, { status: 401 });
  }
  const parsed = requestSchema.safeParse(
    await request.json().catch(() => null),
  );
  if (!parsed.success) {
    return NextResponse.json({ error: "Unknown request." }, { status: 400 });
  }
  try {
    return NextResponse.json(await kotQueue().run(parsed.data), {
      headers: { "cache-control": "no-store" },
    });
  } catch (error) {
    console.warn(
      `[kot] the queue could not run: ${error instanceof Error ? error.message.slice(0, 120) : "error"}`,
    );
    return NextResponse.json(
      { error: "The KOT queue could not run." },
      { status: 503 },
    );
  }
}
