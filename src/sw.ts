/// <reference lib="esnext" />
/// <reference lib="webworker" />
import {
  CacheFirst,
  ExpirationPlugin,
  NetworkOnly,
  Serwist,
  StaleWhileRevalidate,
  type PrecacheEntry,
  type RuntimeCaching,
  type SerwistGlobalConfig,
} from "serwist";

import {
  classifyRuntimeCache,
  isSafePrecacheUrl,
  PURGE_ON_ACTIVATE_CACHE_NAMES,
  STATIC_CACHE_NAMES,
} from "./lib/pwa/cache-policy";

declare global {
  interface WorkerGlobalScope extends SerwistGlobalConfig {
    __SW_MANIFEST: (PrecacheEntry | string)[] | undefined;
  }
}

declare const self: ServiceWorkerGlobalScope;

const safePrecacheEntries = (self.__SW_MANIFEST ?? []).filter((entry) => {
  const url = typeof entry === "string" ? entry : entry.url;
  return isSafePrecacheUrl(url);
});

function matchKind(expected: ReturnType<typeof classifyRuntimeCache>) {
  return ({
    request,
    sameOrigin,
    url,
  }: {
    request: Request;
    sameOrigin: boolean;
    url: URL;
  }) =>
    classifyRuntimeCache({
      method: request.method,
      sameOrigin,
      pathname: url.pathname,
      search: url.search,
      destination: request.destination,
      mode: request.mode,
      rscHeader: request.headers.get("RSC"),
      prefetchHeader: request.headers.get("Next-Router-Prefetch"),
      stateTreeHeader: request.headers.get("Next-Router-State-Tree"),
      acceptHeader: request.headers.get("Accept"),
      contentTypeHeader: request.headers.get("Content-Type"),
    }) === expected;
}

const staticOnlyCaching: RuntimeCaching[] = [
  {
    matcher: matchKind("network-only"),
    handler: new NetworkOnly(),
  },
  {
    matcher: matchKind("static-font"),
    handler: new CacheFirst({
      cacheName: STATIC_CACHE_NAMES.font,
      plugins: [
        new ExpirationPlugin({
          maxEntries: 16,
          maxAgeSeconds: 30 * 24 * 60 * 60,
          maxAgeFrom: "last-used",
        }),
      ],
    }),
  },
  {
    matcher: matchKind("static-image"),
    handler: new StaleWhileRevalidate({
      cacheName: STATIC_CACHE_NAMES.image,
      plugins: [
        new ExpirationPlugin({
          maxEntries: 64,
          maxAgeSeconds: 30 * 24 * 60 * 60,
          maxAgeFrom: "last-used",
        }),
      ],
    }),
  },
  {
    matcher: matchKind("static-js"),
    handler: new CacheFirst({
      cacheName: STATIC_CACHE_NAMES.js,
      plugins: [
        new ExpirationPlugin({
          maxEntries: 64,
          maxAgeSeconds: 24 * 60 * 60,
          maxAgeFrom: "last-used",
        }),
      ],
    }),
  },
  {
    matcher: matchKind("static-css"),
    handler: new CacheFirst({
      cacheName: STATIC_CACHE_NAMES.css,
      plugins: [
        new ExpirationPlugin({
          maxEntries: 32,
          maxAgeSeconds: 24 * 60 * 60,
          maxAgeFrom: "last-used",
        }),
      ],
    }),
  },
  {
    matcher: /.*/i,
    handler: new NetworkOnly(),
  },
];

const serwist = new Serwist({
  precacheEntries: safePrecacheEntries,
  skipWaiting: true,
  clientsClaim: true,
  navigationPreload: true,
  runtimeCaching: staticOnlyCaching,
  fallbacks: {
    entries: [
      {
        url: "/offline",
        matcher({ request }) {
          return request.destination === "document";
        },
      },
    ],
  },
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    Promise.all(
      PURGE_ON_ACTIVATE_CACHE_NAMES.map((cacheName) =>
        caches.delete(cacheName),
      ),
    ),
  );
});

serwist.addEventListeners();
