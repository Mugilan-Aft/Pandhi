import { Suspense, type ReactNode } from "react";
import type { Metadata, Viewport } from "next";
import localFont from "next/font/local";
import { cookies } from "next/headers";
import { SerwistProvider } from "@serwist/turbopack/react";

import { SwDevCleanup } from "@/components/staff/sw-dev-cleanup";

import { Providers, type ColorMode } from "@/app/providers";
import { pwaThemeColor } from "@/themes/restaurant";

import "./globals.css";
import { PageLoader } from "@/components/staff/page-loader";

const jakarta = localFont({
  src: [
    {
      path: "./fonts/plus-jakarta-sans-400.woff2",
      weight: "400",
      style: "normal",
    },
    {
      path: "./fonts/plus-jakarta-sans-500.woff2",
      weight: "500",
      style: "normal",
    },
    {
      path: "./fonts/plus-jakarta-sans-600.woff2",
      weight: "600",
      style: "normal",
    },
    {
      path: "./fonts/plus-jakarta-sans-700.woff2",
      weight: "700",
      style: "normal",
    },
  ],
  display: "swap",
  variable: "--font-jakarta",
});

const manrope = localFont({
  src: [
    { path: "./fonts/manrope-400.woff2", weight: "400", style: "normal" },
    { path: "./fonts/manrope-500.woff2", weight: "500", style: "normal" },
    { path: "./fonts/manrope-600.woff2", weight: "600", style: "normal" },
    { path: "./fonts/manrope-700.woff2", weight: "700", style: "normal" },
  ],
  display: "swap",
  variable: "--font-manrope",
});

const sora = localFont({
  src: [
    { path: "./fonts/sora-400.woff2", weight: "400", style: "normal" },
    { path: "./fonts/sora-500.woff2", weight: "500", style: "normal" },
    { path: "./fonts/sora-600.woff2", weight: "600", style: "normal" },
    { path: "./fonts/sora-700.woff2", weight: "700", style: "normal" },
  ],
  display: "swap",
  variable: "--font-sora",
});

const figtree = localFont({
  src: [
    { path: "./fonts/figtree-400.woff2", weight: "400", style: "normal" },
    { path: "./fonts/figtree-500.woff2", weight: "500", style: "normal" },
    { path: "./fonts/figtree-600.woff2", weight: "600", style: "normal" },
    { path: "./fonts/figtree-700.woff2", weight: "700", style: "normal" },
  ],
  display: "swap",
  variable: "--font-figtree",
});

/** Tamil UI/input glyphs — falls behind Jakarta in the theme font stack. */
const notoTamil = localFont({
  src: [
    {
      path: "./fonts/noto-sans-tamil-400.woff2",
      weight: "400",
      style: "normal",
    },
    {
      path: "./fonts/noto-sans-tamil-700.woff2",
      weight: "700",
      style: "normal",
    },
  ],
  display: "swap",
  variable: "--font-noto-tamil",
});

export const metadata: Metadata = {
  applicationName: "Pandhi",
  title: "Pandhi",
  description:
    "PANDHI is a modern restaurant management and POS platform inspired by traditional Tamil dining culture. It simplifies restaurant operations through seamless billing, order management, inventory tracking, and business insights — bringing tradition and technology together.",
  manifest: "/manifest.webmanifest",
  appleWebApp: {
    capable: true,
    title: "Pandhi",
    statusBarStyle: "default",
  },
  icons: {
    icon: [
      { url: "/favicon.ico", sizes: "16x16 32x32 48x48" },
      { url: "/icons/icon-192.png", sizes: "192x192", type: "image/png" },
    ],
    apple: [{ url: "/icons/apple-touch-icon.png", sizes: "180x180" }],
  },
};

export const viewport: Viewport = {
  themeColor: pwaThemeColor,
  width: "device-width",
  initialScale: 1,
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <body
        suppressHydrationWarning
        className={`${jakarta.className} ${jakarta.variable} ${manrope.variable} ${sora.variable} ${figtree.variable} ${notoTamil.variable}`}
      >
        {process.env.NODE_ENV === "production" ? (
          <SerwistProvider swUrl="/serwist/sw.js" reloadOnOnline={false}>
            <Suspense fallback={<PageLoader variant="screen" />}>
              <ThemedDocument>{children}</ThemedDocument>
            </Suspense>
          </SerwistProvider>
        ) : (
          <>
            <SwDevCleanup />
            <Suspense fallback={<PageLoader variant="screen" />}>
              <ThemedDocument>{children}</ThemedDocument>
            </Suspense>
          </>
        )}
      </body>
    </html>
  );
}

async function ThemedDocument({ children }: { children: ReactNode }) {
  const cookieStore = await cookies();
  const stored = cookieStore.get("pos-theme")?.value;
  const initialMode: ColorMode | null =
    stored === "dark" || stored === "light" ? stored : null;

  return <Providers initialMode={initialMode}>{children}</Providers>;
}
