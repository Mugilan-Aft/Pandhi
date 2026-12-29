import { spawn } from "node:child_process";

import { NextResponse } from "next/server";
import { z } from "zod";

import { currentStaff } from "@/lib/auth/dal";
import { dataProxyEnabled } from "@/lib/db/data-proxy";
import { downloadsDir, revealArgument } from "@/lib/files/save-to-downloads";

const fail = (status: number, error: string) =>
  NextResponse.json({ error }, { status });

const bodySchema = z.object({ name: z.string().max(200) });

/**
 * Desktop till only: opens Windows Explorer with a saved file selected. The
 * browser sends a file name, never a path, and the file must be in Downloads.
 * Explorer selects it and does not open it.
 */
export async function POST(request: Request): Promise<Response> {
  const dir = downloadsDir();
  if (!dataProxyEnabled() || !dir) {
    return fail(404, "Files are saved by the browser here.");
  }
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return fail(403, "Cross-site requests are not allowed.");
  }
  if (!(await currentStaff())) {
    return fail(401, "Sign in again to open Downloads.");
  }
  const body = bodySchema.safeParse(await request.json().catch(() => null));
  const argument = body.success
    ? await revealArgument(body.data.name, dir)
    : null;
  if (!argument) {
    return fail(404, "That file is no longer in Downloads.");
  }
  return new Promise((resolve) => {
    const explorer = spawn("explorer.exe", [argument], {
      detached: true,
      stdio: "ignore",
      // Explorer reads /select,"path" itself and does not accept Node's quoting.
      windowsVerbatimArguments: true,
    });
    explorer.once("error", () =>
      resolve(fail(500, "Windows Explorer could not be opened.")),
    );
    explorer.once("spawn", () => {
      explorer.unref();
      resolve(NextResponse.json({ ok: true }));
    });
  });
}
