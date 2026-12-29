import { expect, test, type Page } from "@playwright/test";

import {
  addRegisterItem,
  testDb,
  checkoutDialog,
  completedBillNo,
  ensureOpenShift,
  signInStaff,
  chooseTakeaway,
  printAndPay,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

/** Rings up one Lime soda and opens the checkout popup. */
async function startSale(page: Page) {
  await addRegisterItem(page, "lime");
  await page.keyboard.press("Enter");
  const pay = checkoutDialog(page);
  await expect(pay).toBeVisible();
  await chooseTakeaway(page);
  return pay;
}

/** Completes with exact cash and returns the bill's customer id. */
async function completeSale(page: Page) {
  await printAndPay(page);
  await expect(
    page.getByRole("dialog", { name: "Order complete" }),
  ).toBeVisible();
  const billNo = await completedBillNo(page);
  await page.getByRole("button", { name: "New order (Enter)" }).click();
  const { data } = await testDb()
    .from("bills")
    .select("customer_id")
    .eq("bill_no", billNo)
    .single();
  return data?.customer_id ?? null;
}

test.describe("checkout customer", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("new, existing and no customer on three sales", async ({ page }) => {
    test.setTimeout(180_000);
    const suffix = Date.now().toString().slice(-6);
    const phone = `98${suffix}11`.slice(0, 10);
    const name = `Checkout guest ${suffix}`;
    const admin = testDb();

    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");

    // 1. New customer: typing never creates one; payment saves and attaches.
    let pay = await startSale(page);
    await pay.getByLabel("Customer name").fill(name);
    await pay.getByLabel("Customer phone").fill(phone);
    await expect(
      pay.getByText("New customer will be saved with this bill"),
    ).toBeVisible();
    const { data: before } = await admin
      .from("customers")
      .select("id")
      .eq("phone", phone);
    expect(before ?? []).toHaveLength(0);
    const newCustomerId = await completeSale(page);
    const { data: created } = await admin
      .from("customers")
      .select("id, name")
      .eq("phone", phone)
      .single();
    expect(created?.name).toBe(name);
    expect(newCustomerId).toBe(created?.id);

    // 2. Existing customer: search by phone, pick the match.
    pay = await startSale(page);
    await pay.getByLabel("Customer phone").fill(phone);
    await pay
      .getByRole("button", { name: new RegExp(`^${name} · ${phone}`) })
      .click();
    await expect(pay.getByLabel("Customer name")).toHaveValue(name);
    await expect(pay.getByText(/ · \d[\d,]* pts$/)).toBeVisible();
    expect(await completeSale(page)).toBe(created?.id);

    // 3. No customer.
    pay = await startSale(page);
    expect(await completeSale(page)).toBeNull();

    // An invalid phone blocks the bill with a message.
    pay = await startSale(page);
    await pay.getByLabel("Customer phone").fill("98765");
    await pay.getByRole("button", { name: "Print bill (Enter)" }).click();
    await expect(
      pay
        .getByText("Enter a 10-digit mobile number, or clear the phone")
        .first(),
    ).toBeVisible();
    await page.keyboard.press("Escape");

    await admin
      .from("customers")
      .update({ deleted_at: new Date().toISOString() })
      .eq("phone", phone);
  });
});
