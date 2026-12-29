import { NextResponse } from "next/server";

import { loadPublicMenu } from "@/lib/public-menu";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const url = new URL(request.url);
  const result = await loadPublicMenu(
    url.searchParams.get("table") ?? "",
    url.searchParams.get("token") ?? "",
  );
  if (!result.ok) {
    return NextResponse.json(
      { error: "This QR is not for ordering — please ask staff." },
      { status: 404 },
    );
  }
  return NextResponse.json(result.menu);
}
