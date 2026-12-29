import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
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
const NOT_FOR_ORDERING = "This QR is not for ordering — please ask staff.";

test.describe("kitchen slips and QR tables", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.beforeAll(async () => {
    await testDb()
      .from("restaurants")
      .update({
        approve_customer_orders: false,
      })
      .eq("id", HARBOUR_ID);
  });

  test("a takeaway prints kitchen slips as separate jobs after the bill", async ({
    page,
  }) => {
    await testDb()
      .from("restaurants")
      .update({ print_counter_kot: true })
      .eq("id", HARBOUR_ID);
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
    // KOTs are separate requestPrint jobs, not in the bill root.
    await expect(page.locator(".pos-print-root .kot")).toHaveCount(0);
    expect(await printCount(page)).toBeGreaterThan(1);
  });

  test("a QR link for a table outside the AC room says so", async ({
    page,
  }) => {
    const { data: tables } = await testDb()
      .from("dining_tables")
      .select("id, qr_token")
      .eq("restaurant_id", HARBOUR_ID)
      .eq("active", true)
      .eq("status", "free");
    const table = tables?.[0];
    expect(table).toBeTruthy();
    // An inactive table is outside the AC room's QR menu.
    await testDb()
      .from("dining_tables")
      .update({ active: false })
      .eq("id", table?.id);
    try {
      await page.goto(`/t/${table?.qr_token}`);
      await expect(page.getByText(NOT_FOR_ORDERING)).toBeVisible();
      await expect(page.getByRole("button", { name: /Add/ })).toHaveCount(0);
    } finally {
      await testDb()
        .from("dining_tables")
        .update({ active: true })
        .eq("id", table?.id);
    }
  });
});
