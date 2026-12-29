import { NextResponse } from "next/server";

import { placePublicOrder, readPublicOrder } from "@/lib/public-order";

export const dynamic = "force-dynamic";

function clientIp(request: Request): string {
  const forwarded = request.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  return forwarded || "local";
}

export async function GET(request: Request) {
  const url = new URL(request.url);
  const order = await readPublicOrder({
    tableCode: url.searchParams.get("table") ?? "",
    token: url.searchParams.get("token") ?? "",
    orderRef: url.searchParams.get("ref") ?? "",
  });
  if (!order) {
    return NextResponse.json(
      { error: "This QR is not for ordering — please ask staff." },
      { status: 404 },
    );
  }
  return NextResponse.json(order);
}

export async function POST(request: Request) {
  let body: {
    table?: unknown;
    token?: unknown;
    lines?: {
      variantId?: unknown;
      qty?: unknown;
      addonIds?: unknown;
      seenUnitPaise?: unknown;
    }[];
  };
  try {
    body = (await request.json()) as typeof body;
  } catch {
    return NextResponse.json(
      { error: "The order could not be placed. Please ask staff." },
      { status: 400 },
    );
  }
  const lines = Array.isArray(body.lines)
    ? body.lines.flatMap((line) =>
        typeof line.variantId === "string" && typeof line.qty === "number"
          ? [
              {
                variantId: line.variantId,
                qty: line.qty,
                addonIds: Array.isArray(line.addonIds)
                  ? line.addonIds.filter((id): id is string => typeof id === "string")
                  : [],
                ...(Number.isInteger(line.seenUnitPaise)
                  ? { seenUnitPaise: line.seenUnitPaise as number }
                  : {}),
              },
            ]
          : [],
      )
    : [];
  const result = await placePublicOrder({
    tableCode: typeof body.table === "string" ? body.table : "",
    token: typeof body.token === "string" ? body.token : "",
    lines,
    ip: clientIp(request),
  });
  if (!result.order) {
    return NextResponse.json(
      {
        error: result.error ?? "The order could not be placed. Please ask staff.",
        pricesChanged: result.pricesChanged ?? false,
      },
      { status: result.pricesChanged ? 409 : 400 },
    );
  }
  return NextResponse.json(result.order);
}
