import { expect, test } from "@playwright/test";

import {
  completedBillNo,
  chooseAcTable,
  checkoutDialog,
  addRegisterItem,
  testDb,
  chooseDiscount,
  ensureOpenShift,
  printCount,
  signInStaff,
  trackPrints,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("point of sale", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("a discounted cash sale finishes from the keyboard and matches the database", async ({
    page,
  }) => {
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();

    await addRegisterItem(page, "dosa");

    // The cart panel quotes takeaway (the counter default) until checkout.
    const panel = page.locator(".pos-bill");
    await expect(panel.getByText("1 item", { exact: true })).toBeVisible();
    const orderSummary = panel.locator(".pos-summary");
    await expect(orderSummary.getByText("Subtotal")).toBeVisible();
    await expect(
      orderSummary.getByText("Payable amount", { exact: true }),
    ).toBeVisible();
    await expect(orderSummary.getByText("₹100.00").last()).toBeVisible();
    await expect(
      panel.getByRole("button", { name: "Continue (Enter)", exact: true }),
    ).toBeEnabled();

    // Enter opens the single checkout popup with the server quote.
    await page.keyboard.press("Enter");
    const pay = checkoutDialog(page);
    await expect(pay).toBeVisible();
    await expect(pay.getByText("₹100.00").last()).toBeVisible();

    // Where the guest eats is asked here; the AC table re-quotes dine-in.
    await chooseAcTable(page);
    await expect(pay.getByText("₹120.00").last()).toBeVisible();

    // F4 opens the discount picker from the popup.
    await page.keyboard.press("F4");
    await chooseDiscount(page, "Membership Silver");
    await expect(pay.getByText("Discount: Membership Silver")).toBeVisible();
    await expect(pay.getByText("−₹6.00")).toBeVisible();
    await expect(pay.getByText("₹114.00").last()).toBeVisible();

    // Cash is chosen already; type what was received. Enter prints the bill
    // with the amount due, and Enter again settles.
    await pay.getByLabel("Amount received").fill("200");
    await expect(pay.getByText("Balance to return")).toBeVisible();
    await expect(pay.getByText("₹86.00")).toBeVisible();
    await pay.getByLabel("Amount received").press("Enter");
    await expect(
      pay.getByRole("button", { name: "Complete payment (Enter)" }),
    ).toBeEnabled();
    // The bill, then the AC table's kitchen slip.
    await expect.poll(() => printCount(page)).toBe(2);
    await pay.getByLabel("Amount received").press("Enter");

    const done = page.getByRole("dialog", { name: "Order complete" });
    await expect(done).toBeVisible();
    const billNo = await completedBillNo(page);
    expect(billNo).toMatch(/^HC\/\d{4}-\d{2}\/\d{6}$/);
    await expect(done.getByText("₹114.00").first()).toBeVisible();
    await expect(done.getByText("₹86.00")).toBeVisible();
    // Paying prints nothing: the guest has the bill already.
    await expect(page.getByRole("button", { name: "Print bill" })).toHaveCount(
      0,
    );
    await expect(
      page.getByRole("button", { name: "New order (Enter)" }),
    ).toBeVisible();
    // GSTIN and FSSAI are not set in the seed: the bill leaves them out
    // (no empty label, no "undefined").
    await expect(page.getByText(/^(GSTIN|FSSAI) /)).toHaveCount(0);
    await expect(page.getByText(/undefined|Not set/)).toHaveCount(0);
    await expect(done.getByText("Cash", { exact: true })).toBeVisible();
    expect(await printCount(page)).toBe(2);

    // Enter starts the next order.
    await page.keyboard.press("Enter");
    await expect(done).toBeHidden();

    const admin = testDb();
    const { data: row, error } = await admin
      .from("bills")
      .select("total_paise, discount_paise, tax_breakup")
      .eq("bill_no", billNo)
      .single();
    expect(error).toBeNull();
    expect(row?.total_paise).toBe(11400);
    expect(row?.discount_paise).toBe(600);
    const tax = (row?.tax_breakup ?? {}) as Record<string, unknown>;
    expect(Number(tax.cgst_paise ?? 0)).toBe(0);
    expect(Number(tax.sgst_paise ?? 0)).toBe(0);
  });
});
