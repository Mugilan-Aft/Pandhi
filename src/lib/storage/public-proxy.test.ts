import { describe, expect, it, vi } from "vitest";

import {
  browserStorageBase,
  browserStorageUrl,
  proxyPublicImage,
  storageTarget,
} from "@/lib/storage/public-proxy";

const BASE = "https://br-x.storage.region.aws.neon.tech";
const LOCAL = "http://127.0.0.1:47613";
const KEY = "menu/r1/item1/photo.jpg";

describe("storageTarget", () => {
  it("maps only the public menu bucket on the configured origin", () => {
    expect(storageTarget(BASE, `${LOCAL}/api/storage/${KEY}?x=1`)?.href).toBe(
      `${BASE}/${KEY}`,
    );
    for (const path of [
      "/api/storage/wastage/r1/a.jpg",
      "/api/storage/expense-attachments/a.jpg",
      "/api/storage/menu/",
      "/api/storage/menu",
      "/api/storage/menu/../wastage/a.jpg",
      "/api/storage/menu/%2e%2e/wastage/a.jpg",
      "/api/storage/menu/a%2Fb.jpg",
      "/api/storage/menu//a.jpg",
      "/api/data/menu/a.jpg",
    ]) {
      expect(storageTarget(BASE, `${LOCAL}${path}`), path).toBeNull();
    }
    expect(
      storageTarget("http://evil.example", `${LOCAL}/api/storage/${KEY}`),
    ).toBeNull();
  });
});

describe("proxyPublicImage", () => {
  const request = (init?: RequestInit) =>
    new Request(`${LOCAL}/api/storage/${KEY}`, init);

  it("returns the image and sends no cookies or headers upstream", async () => {
    const fetchFn = vi.fn(
      async () =>
        new Response("bytes", {
          headers: { "content-type": "image/jpeg", "set-cookie": "a=1" },
        }),
    );
    const response = await proxyPublicImage(
      request({ headers: { cookie: "session=secret" } }),
      BASE,
      fetchFn as unknown as typeof fetch,
    );
    expect(response.status).toBe(200);
    expect(await response.text()).toBe("bytes");
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(response.headers.get("x-content-type-options")).toBe("nosniff");
    const init = (fetchFn.mock.calls[0] as unknown as [URL, RequestInit])[1];
    expect(init.headers).toBeUndefined();
    expect(init.redirect).toBe("error");
  });

  it("refuses non-images, cross-site calls and failures", async () => {
    const answer = (response: Response) =>
      proxyPublicImage(
        request(),
        BASE,
        (async () => response) as unknown as typeof fetch,
      );
    expect(
      (
        await answer(
          new Response("<html>", { headers: { "content-type": "text/html" } }),
        )
      ).status,
    ).toBe(404);
    expect((await answer(new Response("", { status: 404 }))).status).toBe(404);
    expect((await answer(new Response("", { status: 500 }))).status).toBe(502);
    const never = vi.fn();
    const crossSite = await proxyPublicImage(
      request({ headers: { "sec-fetch-site": "cross-site" } }),
      BASE,
      never as unknown as typeof fetch,
    );
    expect(crossSite.status).toBe(403);
    expect(never).not.toHaveBeenCalled();
    const offline = await proxyPublicImage(request(), BASE, (async () => {
      throw new TypeError("fetch failed");
    }) as unknown as typeof fetch);
    expect(offline.status).toBe(502);
  });
});

describe("browser URLs", () => {
  it("go through the local server only in the desktop build", () => {
    expect(browserStorageBase(BASE, false)).toBe(BASE);
    expect(browserStorageBase(BASE, true)).toBe("/api/storage");
    expect(browserStorageUrl(`${BASE}/${KEY}`, true)).toBe(
      `/api/storage/${KEY}`,
    );
    expect(browserStorageUrl(`${BASE}/${KEY}`, false)).toBe(`${BASE}/${KEY}`);
    expect(browserStorageUrl("/logo.png", true)).toBe("/logo.png");
  });
});
