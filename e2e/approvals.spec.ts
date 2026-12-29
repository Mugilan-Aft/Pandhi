import { expect, test, type Page } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseTakeaway,
  printAndPay,
  completedBillNo,
  ensureOpenShift,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";
const CASHIER_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const RULE = "Manager special";

async function orderAtCheckout(page: Page) {
  await page.goto("/pos");
  await addRegisterItem(page, "lime");
  await page.keyboard.press("Enter");
  const pay = checkoutDialog(page);
  await expect(pay).toBeVisible();
  return pay;
}

/** Opens the discount list; the less used ones are behind More. */
async function openDiscounts(page: Page) {
  await checkoutDialog(page)
    .getByRole("button", { name: "Change discount (F4)" })
    .click();
  const list = page.getByRole("dialog", { name: "Discount" });
  await expect(list).toBeVisible();
  const more = list.getByRole("button", { name: "More" });
  if (await more.isVisible()) {
    await more.click();
  }
  return list;
}

/** Asks for the discount with a reason, and goes back to checkout. */
async function ask(page: Page, reason: string) {
  const list = await openDiscounts(page);
  await list.getByRole("button", { name: new RegExp(`^${RULE}, `) }).click();
  await list.getByLabel(`Why ${RULE}?`).fill(reason);
  await list
    .getByRole("button", { name: "Ask a manager", exact: true })
    .click();
  await expect(
    list.getByRole("button", { name: `${RULE}, waiting for a manager` }),
  ).toBeDisabled();
  await page.keyboard.press("Escape");
}

async function answer(manager: Page, reason: string, button: string) {
  await manager.getByRole("button", { name: /^Notifications/ }).click();
  const notices = manager.getByRole("dialog", { name: "Notifications" });
  const request = notices.getByText(
    new RegExp(`asks for ${RULE} on an order of .*${reason}`),
  );
  await expect(request).toBeVisible();
  await expect(notices.getByLabel(/PIN/)).toHaveCount(0);
  await notices.getByRole("button", { name: `${button} ${RULE}` }).click();
  await expect(request).toHaveCount(0);
  await manager.keyboard.press("Escape");
}

test.describe("approvals without a PIN", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.beforeEach(async () => {
    // Left over from an earlier run.
    await testDb()
      .from("discount_requests")
      .update({ status: "declined" })
      .eq("restaurant_id", HARBOUR_ID);
  });

  test("UPI without a UTR needs a reason and no PIN", async ({ page }) => {
    await page.addInitScript(() => {
      window.print = () => {};
    });
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    const pay = checkoutDialog(page);
    await expect(pay).toBeVisible();
    await chooseTakeaway(page);
    await pay.getByRole("radio", { name: /^UPI/ }).click();

    await expect(
      pay.getByRole("combobox", { name: "Why no UTR?" }),
    ).toBeVisible();
    await expect(pay.getByLabel(/PIN/)).toHaveCount(0);
    await expect(pay.getByText(/marked confirmed without UTR/)).toBeVisible();
    await printAndPay(page);

    const billNo = await completedBillNo(page);
    expect(billNo).not.toBe("");
    const { data: bill } = await testDb()
      .from("bills")
      .select("id, status")
      .eq("bill_no", billNo)
      .single();
    expect(bill?.status).toBe("settled");
    const { data: payments } = await testDb()
      .from("payments")
      .select("confirmed_without_utr")
      .eq("bill_id", bill?.id ?? "");
    expect(payments?.[0]?.confirmed_without_utr).toBe(true);
    const { data: events } = await testDb()
      .from("bill_events")
      .select("reason")
      .eq("bill_id", bill?.id ?? "")
      .eq("action", "upi_confirmed_without_utr");
    expect(events?.[0]?.reason).toBe("Payment seen on the customer's phone");
  });

  test("a cashier asks for a discount, serves the next guest, and adds it when a manager approves", async ({
    page,
    browser,
  }) => {
    test.setTimeout(180_000);
    await page.addInitScript(() => {
      window.print = () => {};
    });
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    const context = await browser.newContext();
    const manager = await context.newPage();
    await signInStaff(manager, "manager.harbour@example.test", "Point of sale");

    // 1. Declined: the order goes on without it.
    const pay = await orderAtCheckout(page);
    await ask(page, "Cold food");
    await expect(pay.getByText(`${RULE}: waiting for a manager`)).toBeVisible();
    await answer(manager, "Cold food", "Decline");
    await expect(pay.getByText(`${RULE}: declined, ask again`)).toBeVisible();

    // 2. Asked again; meanwhile the till is free for another guest.
    await ask(page, "Regular guest");
    await page.keyboard.press("Escape");
    await expect(pay).toBeHidden();
    await page.keyboard.press("F2");
    await expect(page.getByText("No items yet.")).toBeVisible();
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await expect(pay).toBeVisible();
    await expect(pay.getByText(`${RULE}: waiting for a manager`)).toHaveCount(
      0,
    );
    await chooseTakeaway(page);
    await printAndPay(page);
    const other = await completedBillNo(page);
    await page.keyboard.press("Enter");

    // 3. Approved: one click puts it on the first order.
    await answer(manager, "Regular guest", "Approve");
    await page.keyboard.press("Alt+1");
    await page.keyboard.press("Enter");
    await expect(pay).toBeVisible();
    await expect(pay.getByText(`${RULE}: approved`)).toBeVisible();
    await pay.getByRole("button", { name: `Add ${RULE}` }).click();
    await expect(pay.getByText(`Discount: ${RULE}`)).toBeVisible();
    await chooseTakeaway(page);
    await printAndPay(page);
    const billNo = await completedBillNo(page);
    expect(billNo).not.toBe(other);

    const { data: bill } = await testDb()
      .from("bills")
      .select("id, discount_paise")
      .eq("bill_no", billNo)
      .single();
    expect(Number(bill?.discount_paise)).toBeGreaterThan(0);
    const { data: events } = await testDb()
      .from("bill_events")
      .select("actor_id, reason")
      .eq("bill_id", bill?.id ?? "")
      .eq("action", "discount_approved");
    expect(events).toHaveLength(1);
    expect(events?.[0]?.actor_id).not.toBe(CASHIER_ID);
    expect(events?.[0]?.reason).toBe(`${RULE}. Regular guest`);
    await context.close();
  });

  test("a manager applies it at once", async ({ page }) => {
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    const pay = await orderAtCheckout(page);
    const list = await openDiscounts(page);
    await list.getByRole("button", { name: RULE, exact: true }).click();
    await expect(pay.getByText(`Discount: ${RULE}`)).toBeVisible();
  });

  test("attendance: click the card and confirm", async ({ page }) => {
    const db = testDb();
    await db
      .from("attendance_entries")
      .update({ clock_out_at: new Date().toISOString() })
      .eq("user_id", CASHIER_ID)
      .is("clock_out_at", null);
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    await page.goto("/attendance");
    const { data: person } = await db
      .from("staff")
      .select("display_name")
      .eq("user_id", CASHIER_ID)
      .single();
    const card = page.getByRole("checkbox", {
      name: new RegExp(`^${person?.display_name}, cashier`),
    });
    for (const action of ["Clock in", "Clock out"]) {
      // The card's own checkbox lies under its text.
      await card.press("Space");
      const dialog = page.getByRole("dialog", {
        name: new RegExp(`^${person?.display_name}`),
      });
      await expect(dialog.getByRole("textbox")).toHaveCount(0);
      await dialog.getByRole("button", { name: action }).click();
      await expect(dialog).toBeHidden();
    }
    const { data: entries } = await db
      .from("attendance_entries")
      .select("recorded_by, clock_out_recorded_by, clock_out_at")
      .eq("user_id", CASHIER_ID)
      .order("clock_in_at", { ascending: false })
      .limit(1);
    expect(entries?.[0]?.clock_out_at).not.toBeNull();
    expect(entries?.[0]?.recorded_by).not.toBe(CASHIER_ID);
    expect(entries?.[0]?.recorded_by).toBe(entries?.[0]?.clock_out_recorded_by);
  });

  test("settings have no approval switches, and reports show the exceptions", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/restaurant");
    await expect(
      page.getByText("Kitchen", { exact: true }).first(),
    ).toBeVisible();
    await expect(page.getByText("Manager approvals")).toHaveCount(0);
    await expect(page.getByText(/\bPIN\b/)).toHaveCount(0);
    await page.goto("/admin/reports");
    await expect(
      page.getByRole("heading", { name: /^Exceptions/ }),
    ).toBeVisible();
    await expect(
      page.getByRole("columnheader", { name: "Changed after print" }),
    ).toBeVisible();
  });
});
