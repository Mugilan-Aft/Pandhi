/**
 * Menu photos and the shop logo, for the desktop till's browser.
 *
 * The WebView resolves names through Windows DNS, so on a PC with broken DNS
 * the storage host is unreachable even though the local server can reach it.
 * The desktop build therefore loads these images from /api/storage/menu/...
 * on its own server (docs/desktop-network.md). Read-only, one fixed origin,
 * and only the public "menu" bucket.
 */

export const STORAGE_PROXY_PREFIX = "/api/storage";

const PUBLIC_BUCKET = "menu";
const SEGMENT = /^[A-Za-z0-9_.-]+$/;
const IMAGE_TYPE = /^image\/(png|jpeg|webp|gif)\b/i;

/** Whether this build sends browser requests through its own server. */
function viaLocalServer(): boolean {
  return process.env.NEXT_PUBLIC_DATA_API_PROXY === "1";
}

/** The base URL the browser should load public storage objects from. */
export function browserStorageBase(
  storageUrl: string | undefined,
  proxied = viaLocalServer(),
): string | undefined {
  return proxied ? STORAGE_PROXY_PREFIX : storageUrl;
}

/** A full storage URL rewritten for the browser; other URLs are unchanged. */
export function browserStorageUrl(
  url: string,
  proxied = viaLocalServer(),
): string {
  if (!proxied) {
    return url;
  }
  try {
    const { pathname } = new URL(url);
    const at = pathname.indexOf(`/${PUBLIC_BUCKET}/`);
    return at < 0 ? url : `${STORAGE_PROXY_PREFIX}${pathname.slice(at)}`;
  } catch {
    return url;
  }
}

/** The upstream object for /api/storage/menu/<key>, or null if not allowed. */
export function storageTarget(base: string, requestUrl: string): URL | null {
  let baseUrl: URL;
  let incoming: URL;
  try {
    baseUrl = new URL(base);
    incoming = new URL(requestUrl);
  } catch {
    return null;
  }
  const prefix = `${STORAGE_PROXY_PREFIX}/${PUBLIC_BUCKET}/`;
  if (baseUrl.protocol !== "https:" || !incoming.pathname.startsWith(prefix)) {
    return null;
  }
  const segments = incoming.pathname.slice(prefix.length).split("/");
  if (
    segments.some(
      (part) => !SEGMENT.test(part) || part === "." || part === "..",
    )
  ) {
    return null;
  }
  const root = `${baseUrl.pathname.replace(/\/$/, "")}/${PUBLIC_BUCKET}/`;
  const target = new URL(baseUrl.origin);
  target.pathname = `${root}${segments.join("/")}`;
  return target.origin === baseUrl.origin && target.pathname.startsWith(root)
    ? target
    : null;
}

function refused(status: number): Response {
  return new Response(null, {
    status,
    headers: { "cache-control": "no-store" },
  });
}

/** Serves one public image. Nothing from the request but its path is used. */
export async function proxyPublicImage(
  request: Request,
  base: string,
  fetchFn: typeof fetch = fetch,
  timeoutMs = 20_000,
): Promise<Response> {
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return refused(403);
  }
  const target = storageTarget(base, request.url);
  if (!target) {
    return refused(400);
  }
  try {
    const upstream = await fetchFn(target, {
      cache: "no-store",
      redirect: "error",
      signal: AbortSignal.timeout(timeoutMs),
    });
    const type = upstream.headers.get("content-type") ?? "";
    if (!upstream.ok || !IMAGE_TYPE.test(type)) {
      await upstream.body?.cancel();
      return refused(upstream.status === 404 || upstream.ok ? 404 : 502);
    }
    return new Response(upstream.body, {
      headers: {
        "content-type": type,
        // Every upload gets a new key, so a stored copy never goes stale.
        "cache-control": "private, max-age=604800",
        "x-content-type-options": "nosniff",
      },
    });
  } catch {
    return refused(502);
  }
}
