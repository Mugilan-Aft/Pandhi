import { expect, test, type Page } from "@playwright/test";

import { addRegisterItem, ensureOpenShift, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

/** Errors nothing caught: in development they open the red error overlay. */
function uncaught(page: Page): string[] {
  const errors: string[] = [];
  page.on("pageerror", (error) => {
    errors.push(`${error.name}: ${error.message}\n${error.stack ?? ""}`);
  });
  return errors;
}

/** Cuts the network for a while, as a dropped hotspot does, then restores it. */
async function dropNetwork(page: Page, act: () => Promise<void>) {
  await page.context().setOffline(true);
  await act();
  // Timers and live updates run while offline.
  await page.waitForTimeout(20_000);
  await page.context().setOffline(false);
  await page.waitForTimeout(5_000);
}

test.describe("a dropped connection", () => {
  test.skip(!local, NO_TEST_BRANCH);
  test.setTimeout(180_000);

  test("the till keeps working and throws nothing uncaught", async ({
    page,
  }) => {
    const errors = uncaught(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");

    await dropNetwork(page, async () => {
      await page.keyboard.press("Enter");
      await page.keyboard.press("F2");
      await page.getByRole("button", { name: /^Notifications/ }).click();
      await page.keyboard.press("Escape");
    });

    expect(errors).toEqual([]);
  });

  test("the tables and notifications throw nothing uncaught", async ({
    page,
  }) => {
    const errors = uncaught(page);
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    await page.goto("/tables");
    await expect(page.getByRole("heading", { level: 1 })).toBeVisible();

    await dropNetwork(page, async () => {
      await page.getByRole("button", { name: /^Notifications/ }).click();
      await page.keyboard.press("Escape");
    });
    await page.goto("/attendance");
    await dropNetwork(page, async () => {});

    expect(errors).toEqual([]);
  });
});
