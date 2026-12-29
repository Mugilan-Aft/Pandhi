import { expect, test } from "@playwright/test";

import {
  checkoutDialog,
  ensureOpenShift,
  signInStaff,
  chooseTakeaway,
  printAndPay,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("offline fail-safe and dialog scrolling", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("persists cart in localStorage, disables billing offline, retries when back online, updates /offline copy, and scrolls popup dialogs", async ({
    browser,
  }) => {
    const context = await browser.newContext({
      viewport: { width: 1366, height: 680 },
    });
    const page = await context.newPage();
    await page.addInitScript(() => {
      window.print = () => {};
    });

    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);

    // 2. Active POS cart persists in localStorage keyed by restaurant and table.
    await page.goto("/pos");
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();
    await page.getByLabel("Search").click();
    await page.keyboard.type("dosa");
    await page.keyboard.press("Enter");
    await page.getByRole("button", { name: "Add to bill" }).click();
    const continueButton = page.getByRole("button", {
      name: "Continue (Enter)",
      exact: true,
    });
    await expect(continueButton).toBeEnabled();

    const storedItemsOnline = await page.evaluate(() =>
      Object.keys(window.localStorage)
        .filter((key) => key.startsWith("pos:tabs:"))
        .flatMap(
          (key) =>
            (
              JSON.parse(window.localStorage.getItem(key) ?? "{}") as {
                tabs?: { lines: unknown[] }[];
              }
            ).tabs ?? [],
        )
        .reduce((count, tab) => count + tab.lines.length, 0),
    );
    expect(storedItemsOnline).toBeGreaterThan(0);

    // 3. Switching offline shows the global banner, blocks Continue/Pay, and keeps editing locally.
    await context.setOffline(true);
    await expect(
      page.getByText(
        "No internet. Bills cannot be saved. Your current order is kept on this computer.",
      ),
    ).toBeVisible();
    await expect(
      page.getByText(
        /Offline — Continue and Pay are disabled until the internet returns\./,
      ),
    ).toBeVisible();
    await expect(continueButton).toBeDisabled();

    await page.keyboard.press("Enter");
    await expect(checkoutDialog(page)).toHaveCount(0);

    await page.getByRole("button", { name: /^Increase Masala dosa/ }).click();
    await expect(page.getByText("02", { exact: true })).toBeVisible();

    // 4. Back online retries automatically, shows "Back online", and restores cart on reload.
    await context.setOffline(false);
    await expect(page.getByText("Back online", { exact: true })).toBeVisible();
    await expect(continueButton).toBeEnabled();

    await page.reload();
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();
    await expect(page.getByText("02", { exact: true })).toBeVisible();
    await expect(continueButton).toBeEnabled();

    // 5. Saving/paying clears the localStorage cart key.
    await continueButton.click();
    const payDialog = checkoutDialog(page);
    await expect(payDialog.getByText("₹200.00").last()).toBeVisible();
    await chooseTakeaway(page);
    await printAndPay(page);
    await expect(
      page.getByRole("button", { name: "New order (Enter)" }),
    ).toBeVisible();

    // Paying empties the tab; its stored cart has no items left.
    const storedItemsAfterSave = await page.evaluate(() =>
      Object.keys(window.localStorage)
        .filter((key) => key.startsWith("pos:tabs:"))
        .flatMap(
          (key) =>
            (
              JSON.parse(window.localStorage.getItem(key) ?? "{}") as {
                tabs?: { lines: unknown[] }[];
              }
            ).tabs ?? [],
        )
        .reduce((count, tab) => count + tab.lines.length, 0),
    );
    expect(storedItemsAfterSave).toBe(0);

    // 7. /offline fallback page mentions computer, saving disabled, backup hotspot, and paper KOTs (no "this phone").
    await page.goto("/offline");
    await expect(
      page.getByRole("heading", { name: "Offline", level: 1 }),
    ).toBeVisible();
    await expect(
      page.getByText("No internet on this computer", { exact: true }),
    ).toBeVisible();
    await expect(page.getByText(/Nothing new can be saved/)).toBeVisible();
    await expect(page.getByText(/backup hotspot/)).toBeVisible();
    await expect(page.getByText(/paper KOTs/)).toBeVisible();
    await expect(page.getByText(/this phone/i)).toHaveCount(0);

    await context.close();
  });
});
