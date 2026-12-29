import { expect, test } from "@playwright/test";

import { testDb } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

// These read and change data, so they run only on a Neon test branch.
test.skip(!e2eEnv(), NO_TEST_BRANCH);

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";

test.use({ viewport: { width: 390, height: 844 } });

test("customer QR flow orders, requests staff/bill, and isolates tables and tenants", async ({
  page,
}) => {
  // The shop name is data: read it rather than assume it.
  const { data: shop } = await testDb()
    .from("restaurants")
    .select("name")
    .eq("id", HARBOUR_ID)
    .single();
  const shopName = shop?.name ?? "";
  expect(shopName).not.toBe("");

  await page.goto("/t/not-a-real-table");
  await expect(page.getByRole("heading", { name: "Table" })).toBeVisible();
  await expect(page.getByText("This table link is not valid.")).toBeVisible();
  await expect(page.getByRole("heading", { name: "H1" })).toHaveCount(0);
  await expect(page.getByText("Masala dosa")).toHaveCount(0);
  await expect(page.getByText("Test Counter")).toHaveCount(0);

  await page.goto("/t/harbour-table-1");
  await expect(page.getByRole("heading", { name: "H1" })).toBeVisible();
  await expect(page.getByText(shopName)).toBeVisible();
  await page.getByRole("button", { name: "Add Lime soda" }).click();
  await expect(page.getByText("Lime soda × 1")).toBeVisible();
  await page.reload();
  await expect(page.getByText("Lime soda × 1")).toBeVisible();
  await page.getByRole("button", { name: "Place order" }).click();
  await expect(page.getByRole("heading", { name: "Your order" })).toBeVisible();
  await expect(page.getByText(/Lime soda × 1/)).toBeVisible();

  await page.getByRole("button", { name: "Call staff" }).click();
  await expect(page.getByText("Staff have been called.")).toBeVisible();

  await page.getByRole("button", { name: "Request bill" }).click();
  await expect(page.getByText("Bill requested.")).toBeVisible();

  await page.getByRole("button", { name: "Pay at the counter" }).click();
  await expect(
    page.getByText("The counter has been told. Pay there when you are ready."),
  ).toBeVisible();

  const orderRef = await page.evaluate(() =>
    sessionStorage.getItem("customer-order:harbour-table-1"),
  );
  expect(orderRef).toMatch(/^[0-9a-f]{32}$/);

  await page.goto("/t/harbour-table-2");
  await expect(page.getByRole("heading", { name: "H2" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Your order" })).toHaveCount(
    0,
  );
  await expect(page.getByText("Your cart is empty.")).toBeVisible();

  await page.goto("/t/test-table-1");
  await expect(page.getByRole("heading", { name: "T1" })).toBeVisible();
  await expect(page.getByText("Test Counter")).toBeVisible();
  await expect(page.getByText(shopName)).toHaveCount(0);
  await expect(page.getByRole("heading", { name: "H1" })).toHaveCount(0);
  await expect(page.getByRole("heading", { name: "Your order" })).toHaveCount(
    0,
  );
  await expect(page.getByText("Lime soda")).toHaveCount(0);

  await page.evaluate((ref) => {
    sessionStorage.setItem("customer-order:test-table-1", ref ?? "");
  }, orderRef);
  await page.reload();
  await expect(page.getByRole("heading", { name: "T1" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Your order" })).toHaveCount(
    0,
  );
  await expect(page.getByText("Lime soda")).toHaveCount(0);
  await expect(page.getByText(shopName)).toHaveCount(0);
});
