import { expect, test } from "@playwright/test";

import {
  checkoutDialog,
  completedBillNo,
  ensureOpenShift,
  printAndPay,
  signInStaff,
  testDb,
  trackPrints,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";
const suffix = Date.now().toString().slice(-5);

test.describe("QR menu in both rooms", () => {
  test.skip(!local, NO_TEST_BRANCH);

  const made: string[] = [];
  const tokens: Record<string, string> = {};

  test.beforeAll(async () => {
    const { data: rooms } = await testDb()
      .from("floors")
      .select("id, service_mode")
      .eq("restaurant_id", HARBOUR_ID)
      .order("sort_order");
    for (const mode of ["table", "counter"] as const) {
      const room = (rooms ?? []).find((each) => each.service_mode === mode);
      const name = `${mode === "table" ? "QA" : "QN"}-${suffix}`;
      const { error } = await testDb()
        .from("dining_tables")
        .insert({
          restaurant_id: HARBOUR_ID,
          floor_id: room?.id ?? "",
          name,
        });
      expect(error).toBeNull();
      const { data: table } = await testDb()
        .from("dining_tables")
        .select("id, qr_token")
        .eq("name", name)
        .single();
      made.push(table?.id ?? "");
      tokens[mode] = table?.qr_token ?? "";
    }
    await testDb()
      .from("restaurants")
      .update({ approve_customer_orders: false, print_counter_kot: true })
      .eq("id", HARBOUR_ID);
  });

  test.afterAll(async () => {
    for (const id of made) {
      await testDb()
        .from("dining_tables")
        .update({ active: false })
        .eq("id", id);
    }
  });

  for (const [mode, area, slip] of [
    ["counter", "non_ac", `Non-AC: QN-${suffix}`],
    ["table", "ac", `Dine In: QA-${suffix}`],
  ] as const) {
    test(`an order from a ${area} table is cooked, billed and paid`, async ({
      page,
      browser,
    }) => {
      test.setTimeout(120_000);
      const guest = await browser.newPage();
      await guest.goto(`/t/${tokens[mode]}`);
      // A tap before the page is ready does nothing: try again.
      await expect(async () => {
        await guest.getByRole("button", { name: "Add Lime soda" }).click();
        await expect(guest.getByText("Lime soda × 1")).toBeVisible({
          timeout: 1_000,
        });
      }).toPass({ timeout: 15_000 });
      await guest.getByRole("button", { name: "Place order" }).click();
      await expect(guest.getByText(/^Your order is placed/)).toBeVisible();
      await guest.close();

      const { data: bill } = await testDb()
        .from("bills")
        .select("id, service_area")
        .eq("table_id", made[mode === "table" ? 0 : 1] ?? "")
        .eq("status", "open")
        .single();
      expect(bill?.service_area).toBe(area);

      // The kitchen slip of either room prints by itself on the till.
      await trackPrints(page);
      await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
      await ensureOpenShift(page);
      await page.goto("/pos");
      await expect
        .poll(
          async () => {
            const { data } = await testDb()
              .from("kots")
              .select("printed_at, source")
              .eq("bill_id", bill?.id ?? "");
            return (data ?? []).map(
              (kot) =>
                `${kot.source} ${kot.printed_at ? "printed" : "waiting"}`,
            );
          },
          { timeout: 40_000 },
        )
        .toEqual(["customer_qr printed"]);

      await page.goto(`/pos?settleBill=${bill?.id}`);
      await expect(checkoutDialog(page)).toBeVisible();
      await printAndPay(page);
      await completedBillNo(page);
      await expect(
        page.locator(".pos-print-root .receipt").getByText(slip),
      ).toBeAttached();
    });
  }

  test("the QR sheet has the cards of both rooms, a room to a page", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/floors/qr-sheet");
    const sheet = page.locator(".qr-sheet-preview");
    for (const name of [`QA-${suffix}`, `QN-${suffix}`]) {
      await expect(sheet.getByText(name, { exact: true })).toBeVisible();
    }
    // Every page holds cards of one room only.
    const rooms = await sheet
      .locator(".qr-sheet-page")
      .evaluateAll((pages) =>
        pages.map(
          (each) =>
            new Set(
              [...each.querySelectorAll(".qr-card-room")].map(
                (room) => room.textContent,
              ),
            ).size,
        ),
      );
    expect(rooms.length).toBeGreaterThan(1);
    expect(new Set(rooms)).toEqual(new Set([1]));
  });
});
