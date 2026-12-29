import { expect, test } from "@playwright/test";

import { testDb, ensureOpenShift, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("settling a table bill in POS", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("opens the selected table bill instead of an empty register draft", async ({
    page,
  }) => {
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);

    const admin = testDb();
    const { data: bills, error: billsError } = await admin
      .from("bills")
      .select("id, bill_no, total_paise, table_id")
      .eq("status", "open")
      .not("table_id", "is", null)
      .order("bill_no", { ascending: false })
      .limit(20);
    expect(billsError).toBeNull();

    let target:
      | {
          id: string;
          bill_no: string;
          total_paise: number;
          table_id: string;
          itemName: string;
        }
      | undefined;
    for (const bill of bills ?? []) {
      if (!bill.table_id) {
        continue;
      }
      const { data: lines, error: linesError } = await admin
        .from("bill_lines")
        .select("item_name")
        .eq("bill_id", bill.id)
        .eq("kind", "item")
        .limit(1);
      expect(linesError).toBeNull();
      const firstLine = lines?.[0];
      if (firstLine) {
        target = {
          ...bill,
          table_id: bill.table_id,
          itemName: firstLine.item_name,
        };
        break;
      }
    }
    if (!target) {
      throw new Error(
        "No open table bill with an item is available for this test.",
      );
    }

    const { data: table, error: tableError } = await admin
      .from("dining_tables")
      .select("name")
      .eq("id", target.table_id)
      .single();
    expect(tableError).toBeNull();
    if (!table) {
      throw new Error("The open bill's table could not be found.");
    }

    await page.goto("/tables");
    await page
      .getByRole("button", { name: new RegExp(`^${table.name}, `) })
      .click();
    const tableDialog = page.getByRole("dialog", {
      name: new RegExp(`^${table.name}, `),
    });
    await expect(
      tableDialog.getByRole("link", { name: "Settle in POS" }),
    ).toBeVisible();
    await tableDialog.getByRole("link", { name: "Settle in POS" }).click();

    await expect(
      page.getByText(`Bill ${target.bill_no}`, { exact: true }),
    ).toBeVisible();
    await expect(
      page.locator(".pos-bill").getByText(target.itemName, { exact: true }),
    ).toBeVisible();
    const payDialog = page.getByRole("dialog", {
      name: `Settle bill ${target.bill_no}`,
    });
    await expect(payDialog).toBeVisible();
  });
});
