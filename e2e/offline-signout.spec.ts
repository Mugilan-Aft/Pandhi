import { expect, test } from "@playwright/test";

import { ensureOpenShift, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const PRIVATE_CACHE_NAMES = [
  "pages",
  "pages-rsc",
  "pages-rsc-prefetch",
  "apis",
  "next-data",
  "static-data-assets",
  "others",
  "cross-origin",
];

const PRIVATE_PREFIXES = [
  "/pos",
  "/tables",
  "/admin",
  "/attendance",
  "/shifts",
  "/api",
];

test.describe("service worker privacy and sign-out cleanup", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("never caches private pages/APIs and clears local caches and drafts on sign-out before offline navigation", async ({
    browser,
  }) => {
    const context = await browser.newContext();
    const page = await context.newPage();

    // 1. Sign in, visit /pos, and add an item so bill UI and localStorage draft exist.
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();

    await page.evaluate(async () => {
      if ("serviceWorker" in navigator) {
        await navigator.serviceWorker.ready;
      }
    });

    await page.getByLabel("Search").click();
    await page.keyboard.type("dosa");
    await page.keyboard.press("Enter");
    await page.getByRole("button", { name: "Add to bill" }).click();
    await expect(
      page.locator(".pos-bill").getByText("1 item", { exact: true }),
    ).toBeVisible();

    // Verify localStorage draft was written before sign-out.
    const draftCountBefore = await page.evaluate(
      () =>
        Object.keys(window.localStorage).filter(
          (key) => key.startsWith("pos:") || key.startsWith("captain:"),
        ).length,
    );
    expect(draftCountBefore).toBeGreaterThan(0);

    // Inspect Cache Storage before sign-out: only static caches allowed, no private pages/APIs.
    const cacheAuditBeforeSignOut = await page.evaluate(async () => {
      const names = await window.caches.keys();
      const urlsByCache: Record<string, string[]> = {};
      for (const name of names) {
        const cache = await window.caches.open(name);
        const requests = await cache.keys();
        urlsByCache[name] = requests.map((req) => new URL(req.url).pathname);
      }
      return { names, urlsByCache };
    });

    for (const forbidden of PRIVATE_CACHE_NAMES) {
      expect(cacheAuditBeforeSignOut.names).not.toContain(forbidden);
    }
    for (const cachedPaths of Object.values(
      cacheAuditBeforeSignOut.urlsByCache,
    )) {
      for (const pathname of cachedPaths) {
        for (const prefix of PRIVATE_PREFIXES) {
          expect(pathname === prefix || pathname.startsWith(`${prefix}/`)).toBe(
            false,
          );
        }
      }
    }

    // 2. Sign out -> clears Cache Storage, localStorage/sessionStorage drafts, and Realtime channels.
    await page.getByRole("button", { name: "Sign out" }).click();
    await page.waitForURL(/\/login/);

    const afterSignOutState = await page.evaluate(async () => {
      const cacheNames = await window.caches.keys();
      const draftLocalKeys = Object.keys(window.localStorage).filter(
        (key) => key.startsWith("pos:") || key.startsWith("captain:"),
      );
      const draftSessionKeys = Object.keys(window.sessionStorage).filter(
        (key) => key.startsWith("pos:") || key.startsWith("captain:"),
      );
      return { cacheNames, draftLocalKeys, draftSessionKeys };
    });
    expect(afterSignOutState.cacheNames).toEqual([]);
    expect(afterSignOutState.draftLocalKeys).toEqual([]);
    expect(afterSignOutState.draftSessionKeys).toEqual([]);

    // 3. Go offline and attempt to open /pos -> confirm no bill data renders.
    await context.setOffline(true);
    await page.goto("/pos").catch(() => null);

    await expect(page.getByText("Detail Transaction")).toHaveCount(0);
    await expect(page.getByText("Total ₹120.00")).toHaveCount(0);
    await expect(page.getByText("Masala dosa")).toHaveCount(0);
    await expect(page.getByRole("button", { name: /Continue/ })).toHaveCount(0);
    await expect(
      page.getByRole("button", { name: "More bill actions" }),
    ).toHaveCount(0);

    await context.close();
  });
});
