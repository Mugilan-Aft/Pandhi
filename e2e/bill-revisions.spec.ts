import { expect, test, type Page } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseTakeaway,
  completedBillNo,
  ensureOpenShift,
  openBillMenuItem,
  printBill,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();
const BILL_NO = /HC\/\d{4}-\d{2}\/\d{6}/;

/** A takeaway of one lime soda, printed and waiting for payment. */
async function printedLime(page: Page): Promise<string> {
  await page.goto("/pos");
  await addRegisterItem(page, "lime");
  await page.keyboard.press("Enter");
  const pay = checkoutDialog(page);
  await expect(pay).toBeVisible();
  await chooseTakeaway(page);
  await printBill(page);
  const title = (await pay.getByRole("heading", { level: 2 }).textContent())!;
  return BILL_NO.exec(title)?.[0] ?? "";
}

/** Settle > Edit items, then the reason; the items are in the cart. */
async function startEdit(page: Page, revision: number) {
  await checkoutDialog(page)
    .getByRole("button", { name: /^Edit items/ })
    .click();
  await expect(
    page.getByText(
      new RegExp(
        `^Editing bill .* \\(revision ${revision}\\)\\. Bill number and token stay the same\\.$`,
      ),
    ),
  ).toBeVisible();
}

async function saveRevision(page: Page, reason = "Guest changed the order") {
  await page
    .getByRole("combobox", { name: "Why is the bill changed?" })
    .click();
  await page.getByRole("option", { name: reason }).click();
  await page.getByRole("button", { name: "Save and print" }).click();
}

async function bill(billNo: string) {
  const { data } = await testDb()
    .from("bills")
    .select("id, status, total_paise, revision_no")
    .eq("bill_no", billNo)
    .single();
  return data;
}

test.describe("bill revisions: same number, same token", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("print, edit, print, edit, pay", async ({ page }) => {
    test.setTimeout(150_000);
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    const billNo = await printedLime(page);
    const first = await bill(billNo);
    const pay = checkoutDialog(page);

    // Revision 2: a dosa more. Settle comes back for the same bill.
    await startEdit(page, 1);
    await addRegisterItem(page, "dosa");
    await saveRevision(page);
    await expect(pay).toBeVisible();
    await expect(pay.getByRole("heading", { level: 2 })).toContainText(billNo);
    await expect(
      pay.getByRole("button", { name: "Edit items · Rev 2" }),
    ).toBeVisible();
    await expect(
      pay.getByRole("button", { name: "Complete payment (Enter)" }),
    ).toBeVisible();

    // Revision 3: another lime.
    await startEdit(page, 2);
    await addRegisterItem(page, "lime");
    await saveRevision(page);
    await expect(
      pay.getByRole("button", { name: "Edit items · Rev 3" }),
    ).toBeVisible();
    await pay.getByRole("button", { name: "Complete payment (Enter)" }).click();
    expect(await completedBillNo(page)).toBe(billNo);

    const paid = await bill(billNo);
    expect(paid?.id).toBe(first?.id);
    expect(paid?.status).toBe("settled");
    expect(paid?.revision_no).toBe(3);
    expect(Number(paid?.total_paise)).toBeGreaterThan(
      Number(first?.total_paise),
    );
    const { data: revisions } = await testDb()
      .from("bill_revisions")
      .select("revision_no")
      .eq("bill_id", first?.id ?? "")
      .order("revision_no");
    expect(revisions?.map((row) => row.revision_no)).toEqual([1, 2, 3]);
    // The kitchen got the dosa and the lime as they were added, nothing twice.
    const { data: tickets } = await testDb()
      .from("kots")
      .select("kind")
      .eq("bill_id", first?.id ?? "");
    const kinds = (tickets ?? []).map((ticket) => ticket.kind);
    expect(kinds).toContain("added");
    expect(kinds).not.toContain("cancel");
  });

  test("a second device revised the bill: the first is told to reload", async ({
    page,
    browser,
  }) => {
    test.setTimeout(150_000);
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    const billNo = await printedLime(page);
    await startEdit(page, 1);
    await addRegisterItem(page, "dosa");

    // Meanwhile, on another PC: the same bill, revised first.
    const context = await browser.newContext();
    const other = await context.newPage();
    await signInStaff(other, "owner.harbour@example.test", "Point of sale");
    await other.goto("/pos");
    await openBillMenuItem(other, "Unpaid bills");
    await other
      .getByRole("dialog", { name: "Unpaid bills" })
      .getByText(billNo)
      .click();
    await other
      .getByRole("button", { name: "Continue (Enter)", exact: true })
      .click();
    await startEdit(other, 1);
    await addRegisterItem(other, "lime");
    await saveRevision(other);
    await expect(
      checkoutDialog(other).getByRole("button", {
        name: "Edit items · Rev 2",
      }),
    ).toBeVisible();
    await context.close();

    // Back on the first PC: its revision 1 is out of date.
    await saveRevision(page);
    await expect(
      page.getByText("This bill was changed on another device, reload it"),
    ).toBeVisible();
    await page.getByRole("button", { name: "Cancel", exact: true }).click();
    const pay = checkoutDialog(page);
    await expect(pay).toBeVisible();
    await expect(
      pay.getByRole("button", { name: "Edit items · Rev 2" }),
    ).toBeVisible();
    expect((await bill(billNo))?.revision_no).toBe(2);
  });

  test("a cashier's lower total waits for a manager", async ({ page }) => {
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    const billNo = await printedLime(page);
    await startEdit(page, 1);
    await addRegisterItem(page, "dosa");
    await page.getByRole("button", { name: /^Remove Lime soda/ }).click();
    await saveRevision(page, "Wrong item");
    await expect(
      page.getByText(
        `Rev 2 of ${billNo} waits for a manager. The bill stays as it was until then.`,
      ),
    ).toBeVisible();
    const row = await bill(billNo);
    expect(row?.revision_no).toBe(1);
    const { data: requests } = await testDb()
      .from("bill_action_requests")
      .select("status, proposed")
      .eq("bill_id", row?.id ?? "");
    expect(requests?.[0]?.status).toBe("pending");
    expect((requests?.[0]?.proposed as { kind?: string } | null)?.kind).toBe(
      "revise",
    );
  });
});
