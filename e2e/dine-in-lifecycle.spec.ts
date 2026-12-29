import { expect, test } from "@playwright/test";

import {
  completedBillNo,
  chooseAcTable,
  checkoutDialog,
  addRegisterItem,
  testDb,
  chooseDiscount,
  ensureOpenShift,
  openFloorMap,
  printBill,
  printCount,
  signInStaff,
  trackPrints,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("dine-in full lifecycle", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("cashier dine-in order -> KOT -> split-payment settle -> manager void", async ({
    browser,
  }) => {
    test.setTimeout(120_000);
    const cashierContext = await browser.newContext();
    const managerContext = await browser.newContext();
    const cashier = await cashierContext.newPage();
    const manager = await managerContext.newPage();

    await trackPrints(cashier);

    // 1. Cashier signs in, ensures open shift, and places a dine-in order on H3 via Floor map.
    await signInStaff(cashier, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(cashier);
    await cashier.goto("/pos");
    await expect(
      cashier.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();

    await openFloorMap(cashier);
    await cashier.getByRole("button", { name: /^H3, / }).click();
    await expect(cashier.getByRole("dialog", { name: /^H3\b/ })).toBeVisible();
    if (
      await cashier
        .getByRole("heading", { name: /^H3\s*Free$/, level: 2 })
        .isVisible()
    ) {
      await cashier.getByRole("button", { name: "Open bill" }).click();
    }
    await expect(
      cashier.getByRole("button", { name: "Add", exact: true }),
    ).toBeVisible();
    await cashier.getByRole("button", { name: "Add", exact: true }).click();
    await expect(
      cashier
        .getByRole("dialog", { name: /^H3\b/ })
        .getByText(/^Bill HC\/.* · \d+ items? · ₹/)
        .first(),
    ).toBeVisible();
    await cashier
      .getByRole("dialog", { name: /^H3\b/ })
      .getByRole("button", { name: "Close" })
      .first()
      .click();

    // 2. Cashier completes a dine-in split-payment settle on the register and sees KOT + receipt.
    await cashier
      .getByRole("dialog", { name: "Floor" })
      .getByRole("button", { name: "Close" })
      .first()
      .click();
    await addRegisterItem(cashier, "dosa");
    await expect(
      cashier.locator(".pos-bill").getByText("Payable amount"),
    ).toBeVisible();

    // Continue opens the single checkout popup; dine-in at an AC table.
    await cashier
      .getByRole("button", { name: "Continue (Enter)", exact: true })
      .click();
    const summary = checkoutDialog(cashier);
    await expect(summary).toBeVisible();
    await chooseAcTable(cashier);
    await expect(summary.getByText("₹120.00").last()).toBeVisible();
    await summary.getByRole("button", { name: "Change discount (F4)" }).click();
    await chooseDiscount(cashier, "Staff meal");
    await expect(summary.getByText("Discount: Staff meal")).toBeVisible();
    await expect(summary.getByText("−₹12.00")).toBeVisible();
    await expect(summary.getByText("₹108.00").last()).toBeVisible();

    // Split payment: cash first, the rest by UPI from the server remainder.
    const pay = summary;
    await pay.getByRole("button", { name: "Split payment" }).click();
    await expect(
      pay.getByRole("button", { name: "Split payment" }),
    ).toHaveAttribute("aria-pressed", "true");
    await pay.getByLabel("First payment, Cash").fill("54");
    await expect(pay.getByText("Rest by UPI")).toBeVisible();
    await expect(pay.getByText("₹54.00").last()).toBeVisible();
    await pay.getByLabel("UTR, last 4").fill("4321");
    // The bill and the AC table's KOT print before the payment, as two jobs.
    await printBill(cashier);
    await expect.poll(() => printCount(cashier)).toBe(2);
    await pay.getByRole("button", { name: "Complete payment (Enter)" }).click();

    await expect(
      cashier.getByRole("dialog", { name: "Order complete" }),
    ).toBeVisible();
    const settledBillNo = await completedBillNo(cashier);
    expect(settledBillNo).toMatch(/^HC\/\d{4}-\d{2}\/\d{6}$/);
    const done = cashier.getByRole("dialog", { name: "Order complete" });
    await expect(done.getByText("Cash", { exact: true })).toBeVisible();
    await expect(done.getByText("UPI", { exact: true })).toBeVisible();
    await expect(done.getByText("₹54.00")).toHaveCount(2);
    // Paying prints nothing more.
    expect(await printCount(cashier)).toBe(2);
    await expect(
      cashier.getByRole("button", { name: "Print bill" }),
    ).toHaveCount(0);

    const { data: settledRow } = await testDb()
      .from("bills")
      .select("total_paise, discount_paise")
      .eq("bill_no", settledBillNo)
      .single();
    expect(settledRow?.total_paise).toBe(10800);
    expect(settledRow?.discount_paise).toBe(1200);

    // 3. Manager signs in and voids the open dine-in bill on H3 with a reason.
    await signInStaff(manager, "manager.harbour@example.test", "Point of sale");
    await openFloorMap(manager);
    await manager.getByRole("button", { name: "H3, Occupied" }).click();
    const h3Dialog = manager.getByRole("dialog", { name: /^H3\b/ });
    await expect(h3Dialog).toBeVisible();
    const openBillText = await h3Dialog
      .getByText(/HC\/\d{4}-\d{2}\/\d{6}/)
      .first()
      .textContent();
    const voidedBillNo =
      openBillText?.match(/HC\/\d{4}-\d{2}\/\d{6}/)?.[0] ?? "";
    expect(voidedBillNo).toMatch(/^HC\/\d{4}-\d{2}\/\d{6}$/);

    await h3Dialog.getByText("More actions").click();
    await manager.getByRole("button", { name: "Delete" }).click();
    const voidDialog = manager
      .getByRole("dialog", { name: "Delete" })
      .filter({ visible: true });
    await expect(voidDialog).toBeVisible();
    // The listed reason is enough: no PIN is asked.
    await expect(voidDialog.getByLabel(/PIN/)).toHaveCount(0);
    await voidDialog.getByRole("button", { name: "Delete" }).click();

    await expect(manager.getByText("Recorded in the audit log.")).toBeVisible();
    await manager
      .getByRole("dialog", { name: /^H3\b/ })
      .getByRole("button", { name: "Close" })
      .first()
      .click();
    await expect(
      manager.getByRole("button", { name: "H3, Free" }),
    ).toBeVisible();

    const admin = testDb();
    const { data: voidedRow } = await admin
      .from("bills")
      .select("status")
      .eq("bill_no", voidedBillNo)
      .single();
    expect(voidedRow?.status).toBe("void");

    await cashierContext.close();
    await managerContext.close();
  });
});
