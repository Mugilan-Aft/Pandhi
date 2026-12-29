import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseNonAc,
  completedBillNo,
  ensureOpenShift,
  printAndPay,
  printBill,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";
const suffix = Date.now().toString().slice(-5);
const room = `Yard ${suffix}`;
const table = `NA-${suffix}`;

test.describe("tables in a Non-AC room", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.afterAll(async () => {
    await testDb()
      .from("dining_tables")
      .update({ active: false })
      .eq("restaurant_id", HARBOUR_ID)
      .eq("name", table);
  });

  test("add one, bill it, and it is free again after payment", async ({
    page,
  }) => {
    test.setTimeout(150_000);
    // 1. The owner adds a Non-AC room and a table in it.
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/floors");
    await page.getByRole("button", { name: "Add floor" }).click();
    const floorDialog = page.getByRole("dialog", { name: "Add floor" });
    await floorDialog.getByLabel("Floor name").fill(room);
    await floorDialog.getByRole("combobox", { name: "Room type" }).click();
    await page.getByRole("option", { name: "Non-AC", exact: true }).click();
    await floorDialog.getByRole("button", { name: "Save floor" }).click();
    await expect(page.getByText(`Added floor ${room}.`)).toBeVisible();

    await page.getByRole("button", { name: "Add table", exact: true }).click();
    const tableDialog = page.getByRole("dialog", { name: "Add table" });
    // The type comes first, and only rooms of that type are offered.
    await expect(
      tableDialog.getByRole("radio", { name: "Non-AC" }),
    ).toBeChecked();
    await expect(
      tableDialog.getByRole("combobox", { name: "Floor" }),
    ).toContainText(room);
    await tableDialog.getByRole("radio", { name: "AC", exact: true }).click();
    await expect(
      tableDialog.getByRole("combobox", { name: "Floor" }),
    ).not.toContainText(room);
    await tableDialog.getByRole("radio", { name: "Non-AC" }).click();
    await tableDialog.getByRole("combobox", { name: "Floor" }).click();
    await page.getByRole("option", { name: room }).click();
    await tableDialog.getByLabel("Table name").fill(table);
    await tableDialog.getByRole("button", { name: "Save table" }).click();
    await expect(page.getByText(`Added table ${table}.`)).toBeVisible();

    // 2. Bill it at the counter.
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseNonAc(page);
    const pay = checkoutDialog(page);
    const choice = pay.getByRole("radiogroup", { name: "Non-AC table" });
    await expect(choice.getByRole("radio", { name: "No table" })).toBeChecked();
    await choice.getByRole("radio", { name: new RegExp(`^${table}`) }).click();
    await printBill(page);
    await expect(
      page.locator(".pos-print-root .receipt").getByText(`Non-AC: ${table}`),
    ).toBeAttached();
    const { data: seated } = await testDb()
      .from("dining_tables")
      .select("id, status")
      .eq("name", table)
      .single();
    expect(seated?.status).toBe("occupied");

    // 3. Paid: the table is free, and the bill is Non-AC at that table.
    await pay.getByRole("button", { name: "Complete payment (Enter)" }).click();
    const billNo = await completedBillNo(page);
    const { data: bill } = await testDb()
      .from("bills")
      .select("status, service_area, table_id")
      .eq("bill_no", billNo)
      .single();
    expect(bill).toEqual({
      status: "settled",
      service_area: "non_ac",
      table_id: seated?.id,
    });
    const { data: free } = await testDb()
      .from("dining_tables")
      .select("status")
      .eq("name", table)
      .single();
    expect(free?.status).toBe("free");

    // 4. The floor map shows the room with its type in words.
    await page.goto("/tables");
    await page.getByRole("radio", { name: `${room} (Non-AC)` }).click();
    await expect(
      page.getByRole("button", { name: `${table}, Free` }),
    ).toBeVisible();

    // 5. Without a table, Enter alone is still enough.
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    await chooseNonAc(page);
    await printAndPay(page);
    const second = await completedBillNo(page);
    const { data: loose } = await testDb()
      .from("bills")
      .select("service_area, table_id")
      .eq("bill_no", second)
      .single();
    expect(loose).toEqual({ service_area: "non_ac", table_id: null });
  });
});
