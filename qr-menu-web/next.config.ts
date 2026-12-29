import path from "node:path";
import { fileURLToPath } from "node:url";

import type { NextConfig } from "next";

const root = path.dirname(fileURLToPath(import.meta.url));

const nextConfig: NextConfig = {
  poweredByHeader: false,
  // This folder is inside the POS repo. Keep the build rooted here so it
  // does not compile the POS app beside it.
  turbopack: { root },
  outputFileTracingRoot: root,
};

export default nextConfig;
