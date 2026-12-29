import { describe, expect, it, vi } from "vitest";

import { dataApiBaseUrl } from "@/lib/db/client";
import {
  forwardRequestHeaders,
  forwardResponseHeaders,
  MAX_BODY_BYTES,
  proxyDataApi,
  upstreamUrl,
} from "@/lib/db/data-proxy";

const BASE = "https://ep-x.apirest.region.aws.neon.tech/neondb/rest/v1";
const LOCAL = "http://127.0.0.1:47613";

describe("upstreamUrl", () => {
  it("maps /api/data/<path>?<query> under the Data API base", () => {
    expect(
      upstreamUrl(
        BASE,
        `${LOCAL}/api/data/bills?select=id,total_paise&status=eq.open&limit=5`,
      )?.href,
    ).toBe(`${BASE}/bills?select=id,total_paise&status=eq.open&limit=5`);
    expect(
      upstreamUrl(`${BASE}/`, `${LOCAL}/api/data/rpc/quote_bill`)?.href,
    ).toBe(`${BASE}/rpc/quote_bill`);
  });

  it("refuses anything that could leave the base", () => {
    const bad = [
      "/api/data/../../admin",
      "/api/data/%2e%2e/secrets",
      "/api/data/a/%2F%2Fevil.example",
      "/api/data/bills/..",
      "/api/data//bills",
      "/api/data/",
      "/api/data",
      "/api/other/bills",
      "/api/data/@evil.example",
      "/api/data/bills:8080",
    ];
    for (const path of bad) {
      expect(upstreamUrl(BASE, `${LOCAL}${path}`), path).toBeNull();
    }
  });

  it("lets the URL parser's dot normalisation stay inside the base", () => {
    expect(upstreamUrl(BASE, `${LOCAL}/api/data/./bills`)?.href).toBe(
      `${BASE}/bills`,
    );
  });

  it("keeps the fixed upstream whatever the request's host", () => {
    const target = upstreamUrl(BASE, "http://evil.example/api/data/bills");
    expect(target?.origin).toBe(new URL(BASE).origin);
  });

  it("refuses a base that is not http(s)", () => {
    expect(upstreamUrl("file:///etc", `${LOCAL}/api/data/x`)).toBeNull();
    expect(upstreamUrl("not a url", `${LOCAL}/api/data/x`)).toBeNull();
  });
});

describe("headers", () => {
  it("forwards the JWT and PostgREST headers, never cookies", () => {
    const forwarded = forwardRequestHeaders(
      new Headers({
        authorization: "Bearer user.jwt.here",
        "content-type": "application/json",
        prefer: "return=representation",
        cookie: "__Secure-neon-auth.session_token=abc",
        "x-forwarded-for": "10.0.0.1",
        origin: LOCAL,
      }),
    );
    expect([...forwarded.keys()].sort()).toEqual([
      "authorization",
      "content-type",
      "prefer",
    ]);
  });

  it("returns only safe response headers, never set-cookie", () => {
    const returned = forwardResponseHeaders(
      new Headers({
        "content-type": "application/json",
        "content-range": "0-4/5",
        "set-cookie": "x=1",
        server: "postgrest",
      }),
    );
    expect(returned.get("set-cookie")).toBeNull();
    expect(returned.get("server")).toBeNull();
    expect(returned.get("content-range")).toBe("0-4/5");
    expect(returned.get("cache-control")).toBe("no-store");
  });
});

describe("proxyDataApi", () => {
  it("forwards method, query, body and JWT to the fixed upstream", async () => {
    const fetchFn = vi.fn(async () =>
      Response.json([{ id: 1 }], {
        status: 201,
        headers: { "set-cookie": "no=1" },
      }),
    );
    const response = await proxyDataApi(
      new Request(`${LOCAL}/api/data/rpc/settle_bill?x=1`, {
        method: "POST",
        headers: {
          authorization: "Bearer jwt",
          "content-type": "application/json",
          cookie: "session=secret",
        },
        body: JSON.stringify({ p_bill_id: "b1" }),
      }),
      BASE,
      fetchFn as unknown as typeof fetch,
    );
    expect(response.status).toBe(201);
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(await response.json()).toEqual([{ id: 1 }]);
    const [url, init] = fetchFn.mock.calls[0] as unknown as [URL, RequestInit];
    expect(url.href).toBe(`${BASE}/rpc/settle_bill?x=1`);
    expect(init.method).toBe("POST");
    expect(init.redirect).toBe("manual");
    const headers = init.headers as Headers;
    expect(headers.get("authorization")).toBe("Bearer jwt");
    expect(headers.get("cookie")).toBeNull();
    expect(new TextDecoder().decode(init.body as ArrayBuffer)).toBe(
      '{"p_bill_id":"b1"}',
    );
  });

  it("refuses bad paths, methods, cross-site calls and large bodies without calling upstream", async () => {
    const fetchFn = vi.fn();
    const call = (url: string, init?: RequestInit) =>
      proxyDataApi(
        new Request(url, init),
        BASE,
        fetchFn as unknown as typeof fetch,
      );

    expect((await call(`${LOCAL}/api/data/../x`)).status).toBe(400);
    expect(
      (await call(`${LOCAL}/api/data/bills`, { method: "OPTIONS" })).status,
    ).toBe(405);
    expect(
      (
        await call(`${LOCAL}/api/data/bills`, {
          headers: { "sec-fetch-site": "cross-site" },
        })
      ).status,
    ).toBe(403);
    expect(
      (
        await call(`${LOCAL}/api/data/bills`, {
          method: "POST",
          body: "x".repeat(MAX_BODY_BYTES + 1),
        })
      ).status,
    ).toBe(413);
    expect(fetchFn).not.toHaveBeenCalled();
  });

  it("answers 502 with a code, not the URL, when Neon is unreachable", async () => {
    const response = await proxyDataApi(
      new Request(`${LOCAL}/api/data/bills`, {
        headers: { authorization: "Bearer jwt" },
      }),
      BASE,
      (async () => {
        throw Object.assign(new TypeError("fetch failed"), {
          cause: { code: "ENOTFOUND" },
        });
      }) as unknown as typeof fetch,
    );
    expect(response.status).toBe(502);
    const body = (await response.json()) as { message: string; code: string };
    expect(body.code).toContain("ENOTFOUND");
    expect(JSON.stringify(body)).not.toContain("neon.tech");
    expect(JSON.stringify(body)).not.toContain("jwt");
  });

  it("sends no body back for HEAD", async () => {
    const response = await proxyDataApi(
      new Request(`${LOCAL}/api/data/bills`, { method: "HEAD" }),
      BASE,
      (async () =>
        new Response("[]", {
          headers: { "content-range": "*/12" },
        })) as unknown as typeof fetch,
    );
    expect(response.headers.get("content-range")).toBe("*/12");
    expect(await response.text()).toBe("");
  });
});

describe("dataApiBaseUrl", () => {
  it("uses the till's own server only when the desktop build asks", () => {
    expect(dataApiBaseUrl(BASE, true, LOCAL)).toBe(`${LOCAL}/api/data`);
    expect(dataApiBaseUrl(BASE, false, LOCAL)).toBe(BASE);
    expect(dataApiBaseUrl(BASE, true, "")).toBe(BASE);
  });
});
