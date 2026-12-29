import { createSerwistRoute } from "@serwist/turbopack";

const revision = "static-only-2";

export const { dynamic, dynamicParams, revalidate, generateStaticParams, GET } =
  createSerwistRoute({
    additionalPrecacheEntries: [
      { url: "/offline", revision },
      { url: "/manifest.webmanifest", revision },
    ],
    swSrc: "src/sw.ts",
    useNativeEsbuild: true,
  });
