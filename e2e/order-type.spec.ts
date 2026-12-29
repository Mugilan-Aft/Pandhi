import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseNonAc,
  completedBillNo,
  ensureOpenShift,
  orderTypeButton,
  printAndPay,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";

const viewports = [
  { width: 1366, height: 650 },
  { width: 1366, height: 768 },
  { width: 1920, height: 1080 },
];

async function openCheckout(page: import("@playwright/test").Page) {
  await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
  await ensureOpenShift(page);
  await page.goto("/pos");
  await addRegisterItem(page, "lime");
  await page.keyboard.press("Enter");
  const pay = checkoutDialog(page);
  await expect(pay).toBeVisible();
  return pay;
}

test.describe("order type", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.describe("with no Non-AC room", () => {
    // Every Non-AC (counter) room is turned into an AC room for this test
    // and turned back afterwards: Non-AC must not depend on one.
    let counterRooms: string[] = [];

    test.beforeAll(async () => {
      const { data } = await testDb()
        .from("floors")
        .select("id")
        .eq("restaurant_id", HARBOUR_ID)
        .eq("service_mode", "counter");
      counterRooms = (data ?? []).map((room) => room.id);
      for (const id of counterRooms) {
        await testDb()
          .from("floors")
          .update({ service_mode: "table" })
          .eq("id", id);
      }
    });

    test.afterAll(async () => {
      for (const id of counterRooms) {
        await testDb()
          .from("floors")
          .update({ service_mode: "counter" })
          .eq("id", id);
      }
    });

    test("a Non-AC sale needs no room and no table", async ({ page }) => {
      const pay = await openCheckout(page);
      await chooseNonAc(page);
      await expect(orderTypeButton(page, "Non-AC")).toHaveAttribute(
        "aria-pressed",
        "true",
      );
      await expect(pay.getByText("Non-AC: no table needed.")).toBeVisible();
      await expect(pay.getByText("No Non-AC floor set up")).toHaveCount(0);
      const complete = pay.getByRole("button", {
        name: "Print bill (Enter)",
      });
      await expect(complete).toBeEnabled();
      await page.keyboard.type("1000");
      await printAndPay(page);
      const billNo = await completedBillNo(page);
      expect(billNo).not.toBe("");

      const { data: bill } = await testDb()
        .from("bills")
        .select("order_type, table_id, service_area")
        .eq("restaurant_id", HARBOUR_ID)
        .eq("bill_no", billNo)
        .single();
      expect(bill).toEqual({
        order_type: "dine_in",
        table_id: null,
        service_area: "non_ac",
      });
    });
  });

  test("AC needs a table before the bill prints", async ({ page }) => {
    const pay = await openCheckout(page);
    await orderTypeButton(page, "AC").click();
    const complete = pay.getByRole("button", {
      name: "Print bill (Enter)",
    });
    await expect(complete).toBeDisabled();
    await expect(
      pay.getByText(/^(Choose a table|No free AC table)$/).first(),
    ).toBeVisible();
  });

  test("clicking the selected option clears it", async ({ page }) => {
    const pay = await openCheckout(page);
    const takeaway = orderTypeButton(page, "Takeaway");
    const complete = pay.getByRole("button", {
      name: "Print bill (Enter)",
    });

    await takeaway.click();
    await expect(takeaway).toHaveAttribute("aria-pressed", "true");
    await expect(complete).toBeEnabled();

    await takeaway.click();
    await expect(takeaway).toHaveAttribute("aria-pressed", "false");
    await expect(complete).toBeDisabled();
    await expect(pay.getByText("Order type is required")).toBeVisible();
  });

  for (const viewport of viewports) {
    test(`no order type label is clipped at ${viewport.width}x${viewport.height}`, async ({
      page,
    }) => {
      await page.setViewportSize(viewport);
      await openCheckout(page);
      const group = checkoutDialog(page).getByRole("group", {
        name: "Order type",
      });
      const groupBox = await group.boundingBox();
      expect(groupBox).not.toBeNull();
      for (const name of ["AC", "Non-AC", "Takeaway"] as const) {
        const button = orderTypeButton(page, name);
        const box = await button.boundingBox();
        expect(box).not.toBeNull();
        // Inside the row, not overflowing it.
        expect(box?.x ?? 0).toBeGreaterThanOrEqual(groupBox?.x ?? 0);
        expect((box?.x ?? 0) + (box?.width ?? 0)).toBeLessThanOrEqual(
          (groupBox?.x ?? 0) + (groupBox?.width ?? 0) + 0.5,
        );
        // Nothing inside the button is cut off or ellipsized.
        const clipped = await button.evaluate((element) =>
          [element, ...element.querySelectorAll("*")].some(
            (node) => node.scrollWidth > node.clientWidth + 1,
          ),
        );
        expect(clipped, `${name} is clipped`).toBe(false);
      }
    });
  }
});
