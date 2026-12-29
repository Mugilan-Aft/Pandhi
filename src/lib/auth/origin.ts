import "server-only";

import { headers } from "next/headers";

/** The address this request came to, as Neon Auth wants it in `origin`. */
export async function requestOrigin(): Promise<string> {
  const headerStore = await headers();
  const host =
    headerStore.get("x-forwarded-host") ??
    headerStore.get("host") ??
    "localhost:3000";
  const proto =
    headerStore.get("x-forwarded-proto") ??
    (host.startsWith("localhost") ? "http" : "https");
  return headerStore.get("origin") ?? `${proto}://${host}`;
}
