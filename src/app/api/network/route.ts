import { NextResponse } from "next/server";

import { dataProxyEnabled } from "@/lib/db/data-proxy";
import {
  latestNetworkDiagnosis,
  runNetworkSelfTest,
} from "@/lib/network-self-test";

/**
 * The till's connection check, for the connection screen. It needs no
 * session, because a PC that cannot reach Neon cannot sign in. Desktop build
 * only, on a server that listens on 127.0.0.1; it returns host names, ports
 * and error codes, never a credential.
 */
function refuse(request: Request): Response | null {
  if (!dataProxyEnabled()) {
    return new Response(null, { status: 404 });
  }
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return new Response(null, { status: 403 });
  }
  return null;
}

const noStore = { headers: { "cache-control": "no-store" } };

export async function GET(request: Request): Promise<Response> {
  return (
    refuse(request) ??
    NextResponse.json(
      {
        diagnosis:
          latestNetworkDiagnosis() ?? (await runNetworkSelfTest(process.env)),
      },
      noStore,
    )
  );
}

export async function POST(request: Request): Promise<Response> {
  return (
    refuse(request) ??
    NextResponse.json(
      { diagnosis: await runNetworkSelfTest(process.env) },
      noStore,
    )
  );
}
