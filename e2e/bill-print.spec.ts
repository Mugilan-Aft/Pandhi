import { expect, test } from "@playwright/test";

import {
  checkoutDialog,
  addRegisterItem,
  testDb,
  ensureOpenShift,
  signInStaff,
  trackPrints,
  chooseTakeaway,
  chooseAcTable,
  completedBillNo,
  openBillMenuItem,
  printBill,
  printCount,
} from "./helpers";
import { PRODUCT_CREDIT } from "../src/lib/brand";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";

/** The print rows of one bill's audit log, oldest first. */
async function printEvents(billId: string): Promise<string[]> {
  const { data } = await testDb()
    .from("bill_events")
    .select("action, at")
    .eq("bill_id", billId)
    .order("at");
  return (data ?? [])
    .map((event) => event.action)
    .filter((action) => action.includes("print"));
}

function pdfPageCount(pdf: Buffer): number {
  return (pdf.toString("latin1").match(/\/Type\s*\/Page[^s]/g) ?? []).length;
}

function amount(text: string): number {
  return Math.round(Number(text.replace(/[^0-9.-]/g, "")) * 100);
}

test.describe("printed bill", () => {
  test.skip(!local, NO_TEST_BRANCH);

  // The bill alone: kitchen slips for counter orders are checked in
  // kitchen-slips.spec.ts.
  test.beforeAll(async () => {
    const { error } = await testDb()
      .from("restaurants")
      .update({ print_counter_kot: false })
      .eq("id", HARBOUR_ID);
    expect(error).toBeNull();
  });

  test.afterAll(async () => {
    await testDb()
      .from("restaurants")
      .update({ print_counter_kot: true })
      .eq("id", HARBOUR_ID);
  });

  test("prints one 80 mm page with the restaurant's own details", async ({
    page,
  }) => {
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "dosa");
    await addRegisterItem(page, "lime");

    await page.keyboard.press("Enter");
    const pay = checkoutDialog(page);
    // Nothing is chosen for the cashier; Takeaway moves focus to the amount.
    await chooseTakeaway(page);
    await expect(
      pay.getByRole("button", { name: "Print bill (Enter)" }),
    ).toBeEnabled();
    await expect(pay.getByLabel("Amount received")).toBeFocused();
    await page.keyboard.type("1000");
    await page.keyboard.press("Enter");
    await expect(
      pay.getByRole("button", { name: "Complete payment (Enter)" }),
    ).toBeEnabled();

    // Before payment: the amount due, and nothing about money received.
    const bill = page.locator(".pos-print-root .receipt");
    await page.emulateMedia({ media: "print" });
    await expect(bill).toBeVisible();
    await expect(bill.locator(".receipt-grand").first()).toHaveText(
      "Amount due",
    );
    await expect(bill).not.toContainText("Grand Total");
    await expect(bill).not.toContainText("Payment:");
    await expect(bill).not.toContainText("Received");
    await expect(bill).not.toContainText("Change");
    expect(await printCount(page)).toBe(1);
    await page.emulateMedia({ media: "screen" });

    await page.keyboard.press("Enter");
    await expect(
      page.getByRole("button", { name: "New order (Enter)" }),
    ).toBeVisible();
    // Paying does not print the bill again.
    expect(await printCount(page)).toBe(1);

    await page.emulateMedia({ media: "print" });
    await expect(bill).toBeVisible();

    // Customer bill only — kitchen slips are separate print jobs.
    await expect(page.locator(".pos-print-root .pos-print")).toHaveCount(1);
    await expect(bill).not.toContainText("KOT");
    await expect(bill.locator(".receipt-brand")).toHaveText(PRODUCT_CREDIT);

    const overflow = await bill.evaluate((element) => {
      return element.scrollWidth > element.clientWidth + 1;
    });
    expect(overflow).toBe(false);

    // ~80 mm content box (4 mm padding each side is inside the bill).
    const box = await bill.boundingBox();
    expect(box).not.toBeNull();
    expect(box!.width).toBeGreaterThan(200);
    expect(box!.width).toBeLessThanOrEqual(Math.round((80 / 25.4) * 96) + 2);

    const pdf = await page.pdf({
      width: "80mm",
      height: "297mm",
      printBackground: true,
    });
    expect(pdfPageCount(pdf)).toBe(1);

    // The header is the restaurant's own data, with no placeholders.
    const { data: shop } = await testDb()
      .from("restaurants")
      .select("name")
      .eq("id", HARBOUR_ID)
      .single();
    await expect(bill.locator(".receipt-name")).toHaveText(shop?.name ?? "");
    await expect(bill).not.toContainText("TAX INVOICE");
    await expect(bill.getByText("Not set")).toHaveCount(0);
    await expect(bill.getByText(/^Date:/)).toBeVisible();
    await expect(bill.getByText(/^Bill No\.: /)).toBeVisible();
    await expect(bill.getByText(/Token No\./)).toBeVisible();
    await expect(bill.getByText(/Takeaway/)).toBeVisible();
    // Brahmins hierarchy: bold shop name, bold Grand Total, 4-column items.
    await expect(bill.locator(".receipt-name")).toHaveCSS(
      "font-weight",
      /^(700|bold)$/,
    );
    await expect(bill.locator(".receipt-grand").first()).toHaveCSS(
      "font-weight",
      /^(700|bold)$/,
    );
    await expect(bill.locator(".receipt-items-head")).toContainText("Item");
    await expect(bill.locator(".receipt-items-head")).toContainText("Qty.");
    await expect(bill.locator(".receipt-items-head")).toContainText("Price");
    await expect(bill.locator(".receipt-items-head")).toContainText("Amount");

    // Line Amount column is before tax, so it adds up to the subtotal.
    const lineAmounts = await bill
      .locator(".receipt-items-row > .receipt-item-num:nth-child(4)")
      .allTextContents();
    expect(lineAmounts).toHaveLength(2);
    const subtotalLabel = bill.locator(".receipt-totals-label", {
      hasText: /Total Qty/,
    });
    const subtotal = await subtotalLabel.evaluate(
      (node) => node.nextElementSibling?.textContent ?? "",
    );
    expect(lineAmounts.reduce((sum, text) => sum + amount(text), 0)).toBe(
      amount(subtotal),
    );
    await expect(bill.locator(".receipt-items")).not.toContainText("Round off");
    await expect(bill.locator(".receipt-grand").first()).toHaveText(
      "Grand Total",
    );
    await expect(bill.locator(".receipt-grand").last()).toContainText("Rs.");

    // Cash shows what was handed over and the change.
    await expect(
      bill.locator(".receipt-totals-label", { hasText: "Received" }),
    ).toBeVisible();
    await expect(
      bill.locator(".receipt-totals-value", { hasText: "1,000.00" }),
    ).toBeVisible();
    await expect(
      bill.locator(".receipt-totals-label", { hasText: "Change" }),
    ).toBeVisible();
    await expect(bill.locator(".receipt-payment-line")).toHaveText(
      "Payment: Cash",
    );
    await expect(bill.locator(".receipt-foot")).not.toBeEmpty();

    // Reprint is still there, and it is logged like the first print.
    await page.emulateMedia({ media: "screen" });
    const billNo = await completedBillNo(page);
    await page.keyboard.press("r");
    await expect.poll(() => printCount(page)).toBe(2);
    const { data: row } = await testDb()
      .from("bills")
      .select("id, total_paise, printed_total_paise, printed_at")
      .eq("bill_no", billNo)
      .single();
    expect(row?.printed_total_paise).toBe(row?.total_paise);
    expect(row?.printed_at).toBeTruthy();
    await expect
      .poll(async () => (await printEvents(row?.id ?? "")).join(","))
      .toBe("bill_printed,bill_printed");
  });

  test("a printer that fails never stops the payment", async ({ page }) => {
    await page.route("**/api/print/receipt", (route) =>
      route.fulfill({
        status: 503,
        contentType: "application/json",
        body: JSON.stringify({ error: "The bill printer is out of paper." }),
      }),
    );
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseTakeaway(page);
    await printBill(page);
    const pay = checkoutDialog(page);
    await expect(
      pay.getByText(
        "The bill did not print. The bill printer is out of paper.",
      ),
    ).toBeVisible();
    await pay.getByRole("button", { name: "Complete payment (Enter)" }).click();
    const done = page.getByRole("dialog", { name: "Order complete" });
    await expect(done.getByText("This bill was not printed.")).toBeVisible();
    const billNo = await completedBillNo(page);
    const { data: row } = await testDb()
      .from("bills")
      .select("id, status, printed_total_paise")
      .eq("bill_no", billNo)
      .single();
    expect(row?.status).toBe("settled");
    expect(row?.printed_total_paise).toBeNull();
    expect(await printEvents(row?.id ?? "")).toEqual(["bill_print_failed"]);
  });

  test("an unpaid takeaway is found again after a reload", async ({ page }) => {
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseTakeaway(page);
    await printBill(page);
    const pay = checkoutDialog(page);
    const title = (await pay.getByRole("heading", { level: 2 }).textContent())!;
    const billNo = /HC\/\d{4}-\d{2}\/\d{6}/.exec(title)?.[0] ?? "";
    expect(billNo).not.toBe("");
    await pay.getByRole("button", { name: "Back", exact: true }).click();
    // The cart is now that bill, so it cannot be billed twice.
    await expect(
      page.getByText(`Bill ${billNo}`, { exact: true }),
    ).toBeVisible();

    await page.reload();
    await openBillMenuItem(page, "Unpaid bills");
    const unpaid = page.getByRole("dialog", { name: "Unpaid bills" });
    await unpaid.getByText(billNo).click();
    await page
      .getByRole("button", { name: "Continue (Enter)", exact: true })
      .click();
    // Printed already, and the total did not change: straight to payment.
    await pay.getByRole("button", { name: "Complete payment (Enter)" }).click();
    expect(await completedBillNo(page)).toBe(billNo);
    expect(await printCount(page)).toBe(0);
  });

  test("a bill changed after it was printed needs new paper and a reason", async ({
    page,
  }) => {
    test.setTimeout(90_000);
    await trackPrints(page);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseAcTable(page);
    await printBill(page);
    const pay = checkoutDialog(page);
    const title = (await pay.getByRole("heading", { level: 2 }).textContent())!;
    const billNo = /HC\/\d{4}-\d{2}\/\d{6}/.exec(title)?.[0] ?? "";
    const { data: row } = await testDb()
      .from("bills")
      .select("id, table_id")
      .eq("bill_no", billNo)
      .single();
    const { data: table } = await testDb()
      .from("dining_tables")
      .select("name")
      .eq("id", row?.table_id ?? "")
      .single();

    // More food is added on the Tables screen.
    await page.goto("/tables");
    await page
      .getByRole("button", { name: new RegExp(`^${table?.name}, `) })
      .click();
    const tableDialog = page.getByRole("dialog", {
      name: new RegExp(`^${table?.name}\\b`),
    });
    await tableDialog.getByRole("button", { name: "Add", exact: true }).click();
    await expect
      .poll(async () => (await printEvents(row?.id ?? "")).join(","))
      .toBe("bill_printed,changed_after_print");
    await page.goto(`/pos?settleBill=${row?.id}`);

    await expect(
      pay.getByText("The total changed after this bill was printed."),
    ).toBeVisible();
    await printBill(page);
    const complete = pay.getByRole("button", {
      name: "Complete payment (Enter)",
    });
    await expect(complete).toBeDisabled();
    await expect(pay.getByText("Say why the bill changed")).toBeVisible();
    await expect(pay.getByLabel(/PIN/)).toHaveCount(0);
    await pay
      .getByRole("combobox", { name: "Why did the bill change?" })
      .click();
    await page.getByRole("option", { name: "Guest added items" }).click();
    await complete.click();
    expect(await completedBillNo(page)).toBe(billNo);
    expect(await printEvents(row?.id ?? "")).toEqual([
      "bill_printed",
      "changed_after_print",
      "bill_printed",
      "print_change_approved",
    ]);
  });
});
