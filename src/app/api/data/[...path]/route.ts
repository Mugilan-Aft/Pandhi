import { getPublicEnv } from "@/lib/env";
import { dataProxyEnabled, proxyDataApi } from "@/lib/db/data-proxy";

// Desktop till only: the browser's Data API calls, forwarded through this
// server so its DNS fallback applies (docs/desktop-network.md). The web
// build answers 404.
async function handle(request: Request): Promise<Response> {
  if (!dataProxyEnabled()) {
    return new Response(null, { status: 404 });
  }
  return proxyDataApi(
    request,
    `${getPublicEnv().NEXT_PUBLIC_SUPABASE_URL.replace(/\/$/, "")}/rest/v1`,
  );
}

export const GET = handle;
export const HEAD = handle;
export const POST = handle;
export const PATCH = handle;
export const PUT = handle;
export const DELETE = handle;
