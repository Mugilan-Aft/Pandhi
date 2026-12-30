import { NextResponse } from "next/server";

import { getSessionUser } from "@/lib/auth/session";
import { PrintFailure } from "@/lib/pos/print-errors";
import { printSlip } from "@/lib/pos/silent-print";

const maxSlip = 20_000;

export async function POST(request: Request) {
  const session = await getSessionUser();
  if (!session.user) {
    return NextResponse.json({ error: "Sign in to print." }, { status: 401 });
  }
  let text = "";
  let kind: "bill" | "kot" = "bill";
  let isTest = false;
  try {
    const body = (await request.json()) as { text?: unknown; kind?: unknown };
    text = typeof body.text === "string" ? body.text : "";
    kind = body.kind === "kot" || body.kind === "test-kot" ? "kot" : "bill";
    isTest = body.kind === "test" || body.kind === "test-kot";
  } catch {
    return NextResponse.json(
      { error: "The bill could not be printed." },
      { status: 400 },
    );
  }
  const slip = text.replace(/\u0000/g, "").trim();
  if (!slip || slip.length > maxSlip) {
    return NextResponse.json(
      { error: "The bill could not be printed." },
      { status: 400 },
    );
  }
  // In development or E2E, skip physical printer spooling for bills/KOTs.
  if (
    process.env.E2E_STAFF_PASSWORD ||
    (process.env.NODE_ENV !== "production" && !isTest)
  ) {
    return NextResponse.json({ ok: true, printer: "dev-noop" });
  }
  try {
    const printed = await printSlip(slip, kind, { isTest });
    return NextResponse.json({ ok: true, printer: printed.printer });
  } catch (error) {
    if (error instanceof PrintFailure) {
      return NextResponse.json(
        { error: error.message, code: error.code },
        { status: 503 },
      );
    }
    return NextResponse.json(
      {
        error: "The bill could not be sent to the printer.",
        code: "SPOOL_FAILED",
      },
      { status: 500 },
    );
  }
}
