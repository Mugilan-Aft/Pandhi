import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseAcTable,
  chooseNonAc,
  chooseTakeaway,
  completedBillNo,
  ensureOpenShift,
  printAndPay,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";
const suffix = Date.now().toString().slice(-5);
const dish = `Roomdosa ${suffix}`;

test.describe("one dish, a price for each room", () => {
  test.skip(!local, NO_TEST_BRANCH);

  const tables: Record<string, { id: string; token: string }> = {};
  let rooms: Record<string, { id: string; name: string }> = {};

  test.beforeAll(async () => {
    const { data } = await testDb()
      .from("floors")
      .select("id, name, service_mode")
      .eq("restaurant_id", HARBOUR_ID)
      .order("sort_order");
    rooms = Object.fromEntries(
      ["table", "counter"].map((mode) => {
        const room = (data ?? []).find((each) => each.service_mode === mode);
        return [mode, { id: room?.id ?? "", name: room?.name ?? "" }];
      }),
    );
    for (const mode of ["table", "counter"]) {
      const name = `P${mode === "table" ? "A" : "N"}-${suffix}`;
      await testDb()
        .from("dining_tables")
        .insert({
          restaurant_id: HARBOUR_ID,
          floor_id: rooms[mode]?.id ?? "",
          name,
        });
      const { data: row } = await testDb()
        .from("dining_tables")
        .select("id, qr_token")
        .eq("name", name)
        .single();
      tables[mode] = { id: row?.id ?? "", token: row?.qr_token ?? "" };
    }
  });

  test.afterAll(async () => {
    for (const table of Object.values(tables)) {
      await testDb()
        .from("dining_tables")
        .update({ active: false })
        .eq("id", table.id);
    }
    await testDb()
      .from("menu_items")
      .update({ active: false })
      .eq("name", dish);
  });

  test("typed once in the dish form, used everywhere", async ({
    page,
    browser,
  }) => {
    test.setTimeout(240_000);
    // 1. All prices are typed while creating the dish.
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/menu");
    await page.getByRole("button", { name: "Add item" }).click();
    const form = page.getByRole("dialog", { name: "Add item" });
    await form.getByLabel("Item name").fill(dish);
    await form.getByRole("combobox", { name: "Category" }).click();
    await page.getByRole("option", { name: "Mains" }).click();
    await form.getByLabel("Price", { exact: true }).fill("100");
    await form
      .getByLabel(new RegExp(`^Price in ${rooms.table?.name}`))
      .fill("120");
    await form
      .getByLabel(new RegExp(`^Price in ${rooms.counter?.name}`))
      .fill("90");
    await form.getByRole("button", { name: "Save", exact: true }).click();
    await expect(page.getByText(`${dish} saved.`)).toBeVisible();
    const row = page.getByRole("row").filter({ hasText: dish });
    for (const price of ["₹100.00", "₹120.00", "₹90.00"]) {
      await expect(row.getByText(price)).toBeVisible();
    }

    // 2. Each QR shows the price of its own room.
    for (const [mode, price, other] of [
      ["counter", "₹90.00", "₹120.00"],
      ["table", "₹120.00", "₹90.00"],
    ] as const) {
      const guest = await browser.newPage();
      await guest.goto(`/t/${tables[mode]?.token}`);
      const card = guest
        .locator("section, article, div")
        .filter({ has: guest.getByRole("button", { name: `Add ${dish}` }) })
        .last();
      await expect(card).toContainText(price);
      await expect(card).not.toContainText(other);
      await guest.close();
    }

    // 3. At the counter: AC, Non-AC and takeaway.
    await ensureOpenShift(page);
    for (const [choose, price] of [
      [chooseAcTable, "₹120.00"],
      [chooseNonAc, "₹90.00"],
      [chooseTakeaway, "₹100.00"],
    ] as const) {
      await page.goto("/pos");
      await addRegisterItem(page, dish);
      await page.keyboard.press("Enter");
      await choose(page);
      // The dish's line, before GST.
      await expect(
        checkoutDialog(page).locator(".pos-review-items"),
      ).toContainText(price);
      await printAndPay(page);
      await completedBillNo(page);
      await page.getByRole("button", { name: "New order (Enter)" }).click();
    }
  });

  test("a guest never pays a price they did not see", async ({ browser }) => {
    const guest = await browser.newPage();
    await guest.goto(`/t/${tables.counter?.token}`);
    await expect(async () => {
      await guest.getByRole("button", { name: `Add ${dish}` }).click();
      await expect(guest.getByText(/Estimated total/)).toBeVisible({
        timeout: 1_000,
      });
    }).toPass({ timeout: 15_000 });

    // The owner changes the Non-AC price while the guest is choosing.
    const { data: item } = await testDb()
      .from("menu_items")
      .select("id")
      .eq("name", dish)
      .single();
    const { data: variant } = await testDb()
      .from("menu_item_variants")
      .select("id")
      .eq("item_id", item?.id ?? "")
      .single();
    await testDb()
      .from("price_list_items")
      .update({ price_paise: 9500 })
      .eq("variant_id", variant?.id ?? "")
      .eq("price_paise", 9000);

    await guest.getByRole("button", { name: /^Place order/ }).click();
    await expect(guest.getByText(/^Prices changed/)).toBeVisible();
    const { data: none } = await testDb()
      .from("bills")
      .select("id")
      .eq("table_id", tables.counter?.id ?? "")
      .eq("status", "open");
    expect(none).toEqual([]);

    // The new price is on screen, and ordering works with it.
    await expect(
      guest.getByText(/Estimated total ₹\d*95\.00|₹\d*95\.00/).first(),
    ).toBeVisible();
    await guest.getByRole("button", { name: /^Place order/ }).click();
    await expect(guest.getByText(/^Your order is placed/)).toBeVisible();
    await guest.close();
  });
});
