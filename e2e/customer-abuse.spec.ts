import { expect, test } from "@playwright/test";

import { testDb, openFloorMap, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

// These read and change data, so they run only on a Neon test branch.
test.skip(!e2eEnv(), NO_TEST_BRANCH);

const harbourRestaurantId = "11111111-1111-4111-8111-111111111111";

test("repeated customer table requests are deduplicated and produce one kitchen ticket", async ({
  browser,
  page,
}) => {
  const admin = testDb();
  const { data: tables, error: tablesError } = await admin
    .from("dining_tables")
    .select("id, name, qr_token")
    .eq("restaurant_id", harbourRestaurantId)
    .eq("active", true);
  if (tablesError) {
    throw new Error(
      `Could not load active customer tables: ${tablesError.message}`,
    );
  }

  let selectedTable: { id: string; name: string; qr_token: string } | undefined;
  for (const table of tables ?? []) {
    const [
      { data: calls, error: callsError },
      { data: pendingBills, error: billsError },
    ] = await Promise.all([
      admin
        .from("service_requests")
        .select("id")
        .eq("table_id", table.id)
        .eq("kind", "call_staff")
        .eq("status", "open")
        .limit(1),
      admin
        .from("bill_events")
        .select("id")
        .eq("table_id", table.id)
        .eq("action", "bill_requested")
        .is("handled_at", null)
        .limit(1),
    ]);
    if (callsError || billsError) {
      throw new Error(
        `Could not inspect customer table state: ${
          callsError?.message ?? billsError?.message
        }`,
      );
    }
    if (calls?.length === 0 && pendingBills?.length === 0) {
      selectedTable = table;
      break;
    }
  }
  if (!selectedTable) {
    throw new Error(
      "No active table without pending customer requests is available",
    );
  }

  await page.goto(`/t/${selectedTable.qr_token}`);
  await expect(
    page.getByRole("heading", { name: selectedTable.name }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Add Lime soda" }).click();
  await page.getByRole("button", { name: "Place order" }).click();
  await expect(page.getByRole("heading", { name: "Your order" })).toBeVisible();

  const callStaffButton = page.getByRole("button", { name: "Call staff" });
  for (let attempt = 0; attempt < 5; attempt += 1) {
    await callStaffButton.click();
    await expect(
      page.getByText(
        attempt === 0
          ? "Staff have been called."
          : "Staff have already been notified.",
      ),
    ).toBeVisible();
  }

  const requestBillButton = page.getByRole("button", { name: "Request bill" });
  await requestBillButton.click();
  await expect(page.getByText("Bill requested.")).toBeVisible();
  await requestBillButton.click();
  await expect(
    page.getByText("Staff have already been notified."),
  ).toBeVisible();

  const { data: callRows, error: callRowsError } = await admin
    .from("service_requests")
    .select("id")
    .eq("table_id", selectedTable.id)
    .eq("kind", "call_staff")
    .eq("status", "open");
  if (callRowsError) {
    throw new Error(
      `Could not verify call-staff deduplication: ${callRowsError.message}`,
    );
  }
  expect(callRows).toHaveLength(1);

  const { data: billRequests, error: billRequestsError } = await admin
    .from("service_requests")
    .select("id")
    .eq("table_id", selectedTable.id)
    .eq("kind", "request_bill")
    .eq("status", "open");
  if (billRequestsError) {
    throw new Error(
      `Could not verify bill-request deduplication: ${billRequestsError.message}`,
    );
  }
  expect(billRequests).toHaveLength(1);

  const { data: billEvents, error: billEventsError } = await admin
    .from("bill_events")
    .select("id")
    .eq("table_id", selectedTable.id)
    .eq("action", "bill_requested")
    .is("handled_at", null);
  if (billEventsError) {
    throw new Error(
      `Could not verify bill event deduplication: ${billEventsError.message}`,
    );
  }
  expect(billEvents).toHaveLength(1);

  const orderRef = await page.evaluate(
    (token) => sessionStorage.getItem(`customer-order:${token}`),
    selectedTable.qr_token,
  );
  if (!orderRef || !/^[0-9a-f]{32}$/.test(orderRef)) {
    throw new Error("The customer order reference was not saved.");
  }
  const { data: order, error: orderError } = await admin
    .from("customer_orders")
    .select("bill_id")
    .eq("order_ref", orderRef)
    .single();
  if (orderError || !order) {
    throw new Error(
      `Could not find the created customer order: ${orderError?.message}`,
    );
  }
  const { data: bill, error: billError } = await admin
    .from("bills")
    .select("bill_no")
    .eq("id", order.bill_id)
    .single();
  if (billError || !bill) {
    throw new Error(`Could not find the order bill: ${billError?.message}`);
  }

  const kitchenContext = await browser.newContext();
  const kitchen = await kitchenContext.newPage();
  await signInStaff(kitchen, "kitchen.harbour@example.test", "Kitchen");
  await expect(
    kitchen.getByRole("article").filter({ hasText: bill.bill_no }),
  ).toHaveCount(1);
  await kitchenContext.close();

  const captainContext = await browser.newContext();
  const captain = await captainContext.newPage();
  await signInStaff(captain, "captain.harbour@example.test", "Tables");
  await captain.goto("/tables?tab=requests");
  for (const kind of ["Call staff", "Bill requested"]) {
    const acknowledgement = captain.getByRole("button", {
      name: `Acknowledge ${selectedTable.name} ${kind}`,
      disabled: false,
    });
    if (await acknowledgement.count()) {
      await acknowledgement.last().click();
    }
    await captain
      .getByRole("button", { name: `Done ${selectedTable.name} ${kind}` })
      .last()
      .click();
  }
  await captainContext.close();

  const cashierContext = await browser.newContext();
  const cashier = await cashierContext.newPage();
  await signInStaff(cashier, "cashier.harbour@example.test", "Point of sale");
  await openFloorMap(cashier);
  await cashier
    .getByRole("button", { name: new RegExp(`^${selectedTable.name},`) })
    .click();
  const tableDialog = cashier.getByRole("dialog", {
    name: new RegExp(`^${selectedTable.name},`),
  });
  await tableDialog.getByRole("button", { name: "Clear bill request" }).click();
  await cashierContext.close();
});
