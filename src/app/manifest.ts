import type { MetadataRoute } from "next";

import { pwaThemeColor } from "@/themes/restaurant";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Restaurant POS",
    short_name: "POS",
    description: "Counter billing, tables and kitchen tickets.",
    start_url: "/pos",
    scope: "/",
    display: "standalone",
    orientation: "portrait",
    background_color: pwaThemeColor,
    theme_color: pwaThemeColor,
    icons: [
      {
        src: "/icons/icon-192.png",
        sizes: "192x192",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/icon-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/icon-maskable-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "maskable",
      },
    ],
  };
}
