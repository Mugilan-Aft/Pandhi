import { describe, expect, it } from "vitest";

import {
  classifyRuntimeCache,
  isPrivatePath,
  isSafePrecacheUrl,
  PRIVATE_ROUTE_PREFIXES,
} from "./cache-policy";

describe("service worker cache policy", () => {
  it("treats all private staff and API routes as NetworkOnly", () => {
    for (const prefix of PRIVATE_ROUTE_PREFIXES) {
      expect(isPrivatePath(prefix)).toBe(true);
      expect(isPrivatePath(`${prefix}/subroute`)).toBe(true);
      expect(
        classifyRuntimeCache({
          method: "GET",
          sameOrigin: true,
          pathname: prefix,
          destination: "document",
          mode: "navigate",
        }),
      ).toBe("network-only");
      expect(
        classifyRuntimeCache({
          method: "GET",
          sameOrigin: true,
          pathname: prefix,
          search: "?_rsc=abc",
          rscHeader: "1",
        }),
      ).toBe("network-only");
    }
    expect(isPrivatePath("/offline")).toBe(false);
    expect(isPrivatePath("/_next/static/chunks/main.js")).toBe(false);
  });

  it("uses NetworkOnly for HTML documents, RSC data, /_next/data, APIs, and cross-origin", () => {
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/login",
        destination: "document",
        mode: "navigate",
      }),
    ).toBe("network-only");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/_next/data/build-id/pos.json",
      }),
    ).toBe("network-only");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: false,
        pathname: "/assets/app.js",
      }),
    ).toBe("network-only");
    expect(
      classifyRuntimeCache({
        method: "POST",
        sameOrigin: true,
        pathname: "/_next/static/chunks/app.js",
      }),
    ).toBe("network-only");
  });

  it("caches only same-origin static JS, CSS, fonts, icons, and images", () => {
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/_next/static/chunks/main.js",
        destination: "script",
      }),
    ).toBe("static-js");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/_next/static/css/app.css",
        destination: "style",
      }),
    ).toBe("static-css");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/_next/static/media/font.woff2",
        destination: "font",
      }),
    ).toBe("static-font");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/icons/icon-192.png",
        destination: "image",
      }),
    ).toBe("static-image");
    expect(
      classifyRuntimeCache({
        method: "GET",
        sameOrigin: true,
        pathname: "/manifest.webmanifest",
      }),
    ).toBe("network-only");
  });

  it("blocks private paths from precache manifest while allowing static chunks and /offline", () => {
    expect(isSafePrecacheUrl("/offline")).toBe(true);
    expect(isSafePrecacheUrl("/manifest.webmanifest")).toBe(true);
    expect(isSafePrecacheUrl("/_next/static/chunks/app.js")).toBe(true);
    expect(isSafePrecacheUrl("/icons/icon-192.png")).toBe(true);
    expect(isSafePrecacheUrl("/pos")).toBe(false);
    expect(isSafePrecacheUrl("/admin/reports")).toBe(false);
    expect(isSafePrecacheUrl("/api/health")).toBe(false);
  });
});
