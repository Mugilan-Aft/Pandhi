import { createHash } from "node:crypto";

import type { Vault } from "@/lib/offline/vault";

/**
 * The last good answer to each read the POS page makes, so the page can open
 * without internet. Only clients created for that purpose use it.
 */

type Saved = {
  status: number;
  headers: [string, string][];
  body: string;
  savedAt: number;
};

const KEPT_HEADERS = ["content-type", "content-range"];
/** Far above any menu; a guard against filling the disk. */
const MAX_BODY = 5 * 1024 * 1024;

export class NoSnapshotError extends Error {
  readonly code = "ENOTFOUND";
  constructor() {
    super("This has not been loaded on this till yet.");
    this.name = "NoSnapshotError";
  }
}

function fileFor(
  userId: string,
  method: string,
  url: string,
  init: RequestInit | undefined,
): string {
  const headers = new Headers(init?.headers);
  const parts = [
    userId,
    method,
    url,
    headers.get("accept-profile") ?? headers.get("content-profile") ?? "",
    headers.get("accept") ?? "",
    typeof init?.body === "string" ? init.body : "",
  ];
  return `read-${createHash("sha256").update(parts.join("\n")).digest("hex").slice(0, 40)}`;
}

export function snapshotFetch(options: {
  vault: Vault;
  userId: string;
  isOffline: () => Promise<boolean>;
  recheck: () => Promise<boolean>;
  /** Hears the age of every saved answer used. */
  onUsed?: (savedAt: number) => void;
  fetchFn?: typeof fetch;
  now?: () => number;
}): typeof fetch {
  const { vault, userId } = options;
  const fetchFn = options.fetchFn ?? fetch;
  const now = options.now ?? Date.now;

  return async (input, init) => {
    const url =
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.href
          : input.url;
    const method = (init?.method ?? "GET").toUpperCase();
    const file = fileFor(userId, method, url, init);

    const saved = async (): Promise<Response> => {
      const entry = await vault.read<Saved>(file);
      if (!entry) {
        throw new NoSnapshotError();
      }
      options.onUsed?.(entry.savedAt);
      return new Response(method === "HEAD" ? null : entry.body, {
        status: entry.status,
        headers: entry.headers,
      });
    };

    if (await options.isOffline()) {
      return saved();
    }
    let response: Response;
    try {
      response = await fetchFn(input, init);
    } catch (error) {
      if (await options.recheck()) {
        return saved();
      }
      throw error;
    }
    if (!response.ok) {
      return response;
    }
    const body = await response.text();
    const headers = KEPT_HEADERS.flatMap((name): [string, string][] => {
      const value = response.headers.get(name);
      return value === null ? [] : [[name, value]];
    });
    if (body.length <= MAX_BODY) {
      const entry: Saved = {
        status: response.status,
        headers,
        body,
        savedAt: now(),
      };
      // The page does not wait for the disk, and works if it is full.
      void vault.write(file, entry).catch(() => {});
    }
    return new Response(
      method === "HEAD" || response.status === 204 ? null : body,
      { status: response.status, headers },
    );
  };
}
