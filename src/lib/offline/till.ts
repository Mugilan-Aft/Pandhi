import "server-only";

import { spawn } from "node:child_process";
import dns from "node:dns";
import net from "node:net";
import path from "node:path";

import { SESSION_COOKIE } from "@/lib/auth/data-token";
import { dataProxyEnabled } from "@/lib/db/data-proxy";
import {
  recallStaff,
  rememberStaff,
  type OfflineCheck,
  type OfflineStaff,
} from "@/lib/offline/identity";
import {
  createReachability,
  type Reachability,
} from "@/lib/offline/reachability";
import { createVault, type KeySealer, type Vault } from "@/lib/offline/vault";

/**
 * The till's offline parts put together with this PC's real files, Windows
 * key protection and network. Null everywhere but the desktop app.
 */

export type Till = { vault: Vault; reachability: Reachability };

function helper(exe: string, mode: string, input: Buffer): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const child = spawn(exe, [mode], {
      windowsHide: true,
      stdio: ["pipe", "pipe", "ignore"],
      timeout: 15_000,
    });
    const chunks: Buffer[] = [];
    child.stdout.on("data", (chunk: Buffer) => chunks.push(chunk));
    child.on("error", reject);
    child.on("close", (code) =>
      code === 0
        ? resolve(Buffer.concat(chunks))
        : reject(new Error("Windows could not protect the till's key.")),
    );
    child.stdin.on("error", () => {});
    child.stdin.end(input);
  });
}

function windowsSealer(exe: string): KeySealer {
  return {
    seal: (plain) => helper(exe, "--pos-protect", plain),
    open: (sealed) => helper(exe, "--pos-unprotect", sealed),
  };
}

/** Opens a connection to Neon Auth, through the DNS fallback, and drops it. */
function canConnect(url: string, timeoutMs = 2500): Promise<boolean> {
  return new Promise((resolve) => {
    let socket: net.Socket | undefined;
    const done = (ok: boolean) => {
      clearTimeout(timer);
      socket?.destroy();
      resolve(ok);
    };
    const timer = setTimeout(() => done(false), timeoutMs);
    const target = new URL(url);
    dns.lookup(target.hostname, { family: 4 }, (error, address) => {
      if (error) {
        done(false);
        return;
      }
      socket = net.connect({ host: address, port: Number(target.port) || 443 });
      socket.once("connect", () => done(true));
      socket.once("error", () => done(false));
    });
  });
}

// The proxy, the pages and the routes are bundled apart but share a process.
const KEY = Symbol.for("annamithra.till");

export function till(): Till | null {
  const exe = process.env.POS_SHELL_EXE?.trim();
  const dir = process.env.POS_CONFIG_DIR?.trim();
  const authUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (
    !dataProxyEnabled() ||
    process.platform !== "win32" ||
    !exe ||
    !dir ||
    !authUrl
  ) {
    return null;
  }
  const holder = globalThis as unknown as Record<symbol, Till | undefined>;
  holder[KEY] ??= {
    vault: createVault(path.join(dir, "offline"), windowsSealer(exe)),
    reachability: createReachability(() => canConnect(authUrl)),
  };
  return holder[KEY];
}

/** True only on the desktop app, when Neon cannot be reached. */
export async function tillIsOffline(): Promise<boolean> {
  return (await till()?.reachability.isOffline()) ?? false;
}

type CookieReader = { get(name: string): { value: string } | undefined };

/** The staff member this till may go on trusting without internet. */
export async function offlineStaff(
  cookies: CookieReader,
): Promise<OfflineCheck> {
  const current = till();
  if (!current) {
    return { staff: null, reason: "none" };
  }
  return recallStaff(current.vault, cookies.get(SESSION_COOKIE)?.value);
}

/** Called after Neon has confirmed who this is. Never fails the page. */
export function noteVerifiedStaff(
  cookies: CookieReader,
  staff: OfflineStaff,
): void {
  const current = till();
  const session = cookies.get(SESSION_COOKIE)?.value;
  if (current && session) {
    void rememberStaff(current.vault, session, staff).catch((error: unknown) =>
      console.warn(
        `[offline] the staff record was not saved: ${error instanceof Error ? error.message.slice(0, 80) : "error"}`,
      ),
    );
  }
}

/** Sign-out, or an account that may no longer use the till. */
export async function forgetOfflineData(): Promise<void> {
  await till()
    ?.vault.clear()
    .catch(() => {});
}
