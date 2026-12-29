import { failureCause } from "@/lib/auth/resilience";

/**
 * Same-origin Data API proxy for the desktop till (docs/desktop-network.md).
 * The browser's Data API requests go to /api/data/... on the till's own
 * loopback server, which forwards them with Node fetch, so the DNS fallback
 * applies. One fixed upstream, the user's own JWT, no cookies, no secrets.
 */

/** Set at build time by next.config.ts for desktop builds. */
export function dataProxyEnabled(): boolean {
  return process.env.NEXT_PUBLIC_DATA_API_PROXY === "1";
}

export const DATA_PROXY_PREFIX = "/api/data";

const SEGMENT = /^[A-Za-z0-9_.-]+$/;

/** Most PostgREST bodies are tiny; a bill with many lines is still far below this. */
export const MAX_BODY_BYTES = 1024 * 1024;

export const FORWARDED_METHODS = new Set([
  "GET",
  "HEAD",
  "POST",
  "PATCH",
  "PUT",
  "DELETE",
]);

const REQUEST_HEADERS = [
  "authorization",
  "content-type",
  "accept",
  "prefer",
  "range",
  "range-unit",
  "accept-profile",
  "content-profile",
] as const;

const RESPONSE_HEADERS = [
  "content-type",
  "content-range",
  "content-location",
  "preference-applied",
  "location",
] as const;

/**
 * The upstream URL for a request to /api/data/<segments>?<query>, or null
 * when the path could leave the Data API base (another host, `..`, encoded
 * slashes, odd characters).
 */
export function upstreamUrl(base: string, requestUrl: string): URL | null {
  let baseUrl: URL;
  let incoming: URL;
  try {
    baseUrl = new URL(base);
    incoming = new URL(requestUrl);
  } catch {
    return null;
  }
  if (baseUrl.protocol !== "https:" && baseUrl.protocol !== "http:") {
    return null;
  }
  const rest = incoming.pathname.startsWith(`${DATA_PROXY_PREFIX}/`)
    ? incoming.pathname.slice(DATA_PROXY_PREFIX.length + 1)
    : null;
  if (!rest) {
    return null;
  }
  const segments = rest.split("/");
  if (
    segments.some(
      (segment) =>
        !SEGMENT.test(segment) || segment === "." || segment === "..",
    )
  ) {
    return null;
  }
  const basePath = baseUrl.pathname.replace(/\/$/, "");
  const target = new URL(baseUrl.href);
  target.pathname = `${basePath}/${segments.join("/")}`;
  target.search = incoming.search;
  target.hash = "";
  if (
    target.origin !== baseUrl.origin ||
    !target.pathname.startsWith(`${basePath}/`)
  ) {
    return null;
  }
  return target;
}

export function forwardRequestHeaders(source: Headers): Headers {
  const headers = new Headers();
  for (const name of REQUEST_HEADERS) {
    const value = source.get(name);
    if (value !== null) {
      headers.set(name, value);
    }
  }
  return headers;
}

export function forwardResponseHeaders(source: Headers): Headers {
  const headers = new Headers({ "cache-control": "no-store" });
  for (const name of RESPONSE_HEADERS) {
    const value = source.get(name);
    if (value !== null) {
      headers.set(name, value);
    }
  }
  return headers;
}

function problem(status: number, message: string, code?: string): Response {
  return Response.json(code ? { message, code } : { message }, {
    status,
    headers: { "cache-control": "no-store" },
  });
}

/** Forwards one browser request to the Data API at `base`. */
export async function proxyDataApi(
  request: Request,
  base: string,
  fetchFn: typeof fetch = fetch,
  timeoutMs = 30_000,
): Promise<Response> {
  if (!FORWARDED_METHODS.has(request.method)) {
    return problem(405, "Method not allowed");
  }
  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return problem(403, "Cross-site requests are not allowed");
  }
  const target = upstreamUrl(base, request.url);
  if (!target) {
    return problem(400, "Not a Data API path");
  }

  let body: ArrayBuffer | undefined;
  if (request.method !== "GET" && request.method !== "HEAD") {
    const declared = Number(request.headers.get("content-length") ?? "0");
    if (declared > MAX_BODY_BYTES) {
      return problem(413, "Request body too large");
    }
    body = await request.arrayBuffer();
    if (body.byteLength > MAX_BODY_BYTES) {
      return problem(413, "Request body too large");
    }
  }

  try {
    const upstream = await fetchFn(target, {
      method: request.method,
      headers: forwardRequestHeaders(request.headers),
      body,
      cache: "no-store",
      redirect: "manual",
      signal: AbortSignal.timeout(timeoutMs),
    });
    return new Response(request.method === "HEAD" ? null : upstream.body, {
      status: upstream.status,
      headers: forwardResponseHeaders(upstream.headers),
    });
  } catch (error) {
    return problem(502, "Data API unreachable", failureCause(error));
  }
}
