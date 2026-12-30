import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { withSerwist } from "@serwist/turbopack";
import type { NextConfig } from "next";

import { fillUnsetEnv } from "./src/lib/env-file";
import { desktopBuildProblem } from "./src/lib/floor/public-site";

const buildProblem = desktopBuildProblem(process.env);
if (buildProblem) {
  throw new Error(buildProblem);
}

fillUnsetEnv(
  process.env,
  readFileSync(resolve(process.cwd(), ".env.example"), "utf8"),
);

const { version: appVersion } = JSON.parse(
  readFileSync(resolve(process.cwd(), "package.json"), "utf8"),
) as { version: string };

const desktopBuild = process.env.DESKTOP_BUILD === "1";
// The till's browser sends Data API calls through its own server, whose DNS
// fallback reaches Neon when Windows DNS cannot (docs/desktop-network.md).
// DATA_API_PROXY=1 turns it on for a non-desktop build, for testing.
const dataApiProxy = desktopBuild || process.env.DATA_API_PROXY === "1";

const nextConfig: NextConfig = {
  env: {
    NEXT_PUBLIC_DATA_API_PROXY: dataApiProxy ? "1" : "",
    NEXT_PUBLIC_APP_VERSION: appVersion,
  },
  distDir: process.env.NEXT_DIST_DIR || ".next",
  // Desktop packaging bundles Node + this standalone tree as a Tauri sidecar.
  // Web/Vercel builds leave this unset so deploy behaviour stays unchanged.
  ...(desktopBuild
    ? {
        output: "standalone" as const,
        // The desktop till serves the prebuilt service worker from
        // public/serwist (scripts/desktop/build-sw.mjs). A static file does
        // not get the header the route sets, and the worker's scope is "/".
        async headers() {
          return [
            {
              source: "/serwist/:path*",
              headers: [{ key: "Service-Worker-Allowed", value: "/" }],
            },
          ];
        },
      }
    : {}),
  // The kitchen display was removed. Old bookmarks open the user's home.
  async redirects() {
    return [{ source: "/kds/:path*", destination: "/", permanent: false }];
  },
  cacheComponents: true,
  partialPrefetching: true,
  allowedDevOrigins: ["127.0.0.1", "10.241.86.62"],
  // The dev-only route badge sat over the staff rail's Sign out. Errors
  // still open the Next.js overlay with this off.
  devIndicators: false,
  // Dev logs print each server action's arguments. Sign-in, staff
  // passwords and PINs pass through server actions, so keep them out.
  logging: {
    serverFunctions: false,
  },
  // Tamil bill footer rasters via @napi-rs/canvas (native .node addon).
  // Turbopack cannot place that binary in ESM chunks ("non-ecmascript
  // placeable asset") — leave the require for Node at runtime.
  serverExternalPackages: ["@napi-rs/canvas"],
  experimental: {
    authInterrupts: true,
    serverActions: {
      // Uploads: menu photos up to 2 MB and the shop logo up to 1 MB, plus
      // the multipart overhead. The default is 1 MB.
      bodySizeLimit: "2200kb",
    },
  },
};

export default withSerwist(nextConfig);
