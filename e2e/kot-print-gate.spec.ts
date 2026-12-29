import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseNonAc,
  chooseTakeaway,
  ensureOpenShift,
  printCount,
  signInStaff,
  testDb,
  trackPrints,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();
const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";

test.describe("KOT print gate at settlement", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.beforeAll(async () => {
    await testDb()
      .from("restaurants")
      .update({ print_counter_kot: true })
      .eq("id", HARBOUR_ID);
  });

  test("Non-AC dine-in prints the bill and its KOT", async ({ page }) => {
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "dosa");
    await page.keyboard.press("Enter");
    await chooseNonAc(page);
    const pay = checkoutDialog(page);
    await expect(
      pay.getByRole("button", { name: "Print bill (Enter)" }),
    ).toBeEnabled();
    await page.keyboard.type("1000");
    await page.keyboard.press("Enter");
    await expect(
      checkoutDialog(page).getByRole("button", {
        name: "Complete payment (Enter)",
      }),
    ).toBeEnabled();
    await page.keyboard.press("Enter");
    await expect(
      page.getByRole("button", { name: "New order (Enter)" }),
    ).toBeVisible();

    await page.emulateMedia({ media: "print" });
    await expect(page.locator(".pos-print-root .receipt")).toHaveCount(1);
    await expect(page.locator(".pos-print-root .kot")).toHaveCount(0);
    await expect(page.locator(".pos-print-root .receipt")).not.toContainText(
      "KOT",
    );
    // The bill and one kitchen slip, as two jobs.
    expect(await printCount(page)).toBe(2);
  });

  test("takeaway prints the bill then KOT job(s)", async ({ page }) => {
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseTakeaway(page);
    await page.keyboard.type("1000");
    await page.keyboard.press("Enter");
    await expect(
      checkoutDialog(page).getByRole("button", {
        name: "Complete payment (Enter)",
      }),
    ).toBeEnabled();
    await page.keyboard.press("Enter");
    await expect(
      page.getByRole("button", { name: "New order (Enter)" }),
    ).toBeVisible();

    await page.emulateMedia({ media: "print" });
    await expect(page.locator(".pos-print-root .receipt")).toHaveCount(1);
    await expect(page.locator(".pos-print-root .kot")).toHaveCount(0);
    // Bill + at least one KOT as separate requestPrint jobs.
    expect(await printCount(page)).toBeGreaterThan(1);
  });
});
