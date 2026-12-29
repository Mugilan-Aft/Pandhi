import { type NextRequest } from "next/server";

import { updateSession } from "@/lib/auth/proxy";

export async function proxy(request: NextRequest) {
  return updateSession(request);
}

export const config = {
  matcher: [
    {
      // No session work for health checks, static files, the service
      // worker or the manifest, and none for link prefetches: each prefetch
      // would otherwise check (and maybe refresh) the session again.
      source:
        "/((?!api/health|api/schema|_next/static|_next/image|favicon.ico|serwist|sw\\.js|manifest\\.webmanifest|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico|woff2?|js|css|map)$).*)",
      missing: [
        { type: "header", key: "next-router-prefetch" },
        { type: "header", key: "purpose", value: "prefetch" },
      ],
    },
  ],
};
