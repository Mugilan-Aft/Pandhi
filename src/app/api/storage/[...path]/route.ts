import { dataProxyEnabled } from "@/lib/db/data-proxy";
import { getSupabaseStoragePublicUrl } from "@/lib/env";
import { resolveStorageBaseUrl } from "@/lib/restaurant/logo";
import { proxyPublicImage } from "@/lib/storage/public-proxy";

// Desktop till only: public menu photos and the logo, fetched by this server
// so its DNS fallback applies (docs/desktop-network.md). The web build
// answers 404.
export async function GET(request: Request): Promise<Response> {
  if (!dataProxyEnabled()) {
    return new Response(null, { status: 404 });
  }
  return proxyPublicImage(
    request,
    resolveStorageBaseUrl() ?? getSupabaseStoragePublicUrl(),
  );
}
