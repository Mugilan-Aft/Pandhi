import { NextResponse } from "next/server";

import { requestPublicBill } from "@/lib/public-order";

export const dynamic = "force-dynamic";

function clientIp(request: Request): string {
  const forwarded = request.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  return forwarded || "local";
}

export async function POST(request: Request) {
  let body: { table?: unknown; token?: unknown; kind?: unknown };
  try {
    body = (await request.json()) as typeof body;
  } catch {
    return NextResponse.json(
      { error: "The bill request could not be sent. Please ask staff." },
      { status: 400 },
    );
  }
  if (body.kind !== undefined && body.kind !== "request_bill") {
    return NextResponse.json(
      { error: "That request is not recognised." },
      { status: 400 },
    );
  }
  const result = await requestPublicBill({
    tableCode: typeof body.table === "string" ? body.table : "",
    token: typeof body.token === "string" ? body.token : "",
    ip: clientIp(request),
  });
  if (!result.ok) {
    return NextResponse.json(
      {
        error:
          result.error ??
          "The bill request could not be sent. Please ask staff.",
      },
      { status: 400 },
    );
  }
  return NextResponse.json({ ok: true, kind: "request_bill" });
}
