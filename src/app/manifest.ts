import type { MetadataRoute } from "next";

import { pwaThemeColor } from "@/themes/restaurant";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Pandhi",
    short_name: "Pandhi",
    description:
      "PANDHI is a modern restaurant management and POS platform inspired by traditional Tamil dining culture. It simplifies restaurant operations through seamless billing, order management, inventory tracking, and business insights — bringing tradition and technology together.",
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
