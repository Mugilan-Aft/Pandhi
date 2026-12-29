import { expect, test, type Page } from "@playwright/test";

import { signInStaff, testDb } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

async function openCustomers(page: Page) {
  await page.setViewportSize({ width: 1366, height: 768 });
  await signInStaff(page, "owner.harbour@example.test", "Point of sale");
  await page.goto("/admin/customers");
  await expect(page.getByRole("radio", { name: "Customers" })).toBeChecked();
}

test.describe("customers page", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("lists real customers only, with a search box and a count", async ({
    page,
  }) => {
    await openCustomers(page);
    const table = page.getByRole("table");
    await expect(table.getByText("9000000001")).toHaveCount(0);
    await expect(page.getByText("Profile", { exact: true })).toHaveCount(0);
    await expect(page.getByRole("combobox", { name: "Customer" })).toHaveCount(
      0,
    );
    for (const header of [
      "Name",
      "Phone",
      "Tier",
      "Points",
      "Visits",
      "Lifetime spend",
      "Last visit",
    ]) {
      await expect(
        table.getByRole("columnheader", { name: header }),
      ).toBeVisible();
    }
    const search = page.getByRole("searchbox", { name: "Search customers" });
    const width = await search.evaluate(
      (el) => el.closest(".astryx-text-input")?.getBoundingClientRect().width,
    );
    expect(width).toBeLessThanOrEqual(321);
    await search.fill("zzzz-no-match");
    await expect(
      page.getByText("No customer matches that name or phone."),
    ).toBeVisible();
    await expect(page.getByText(/^0 of \d+ customers$/)).toBeVisible();
  });

  test("adds a customer with an optional birthday in DD/MM/YYYY", async ({
    page,
  }) => {
    const phone = `98${String(Date.now()).slice(-8)}`;
    await openCustomers(page);
    await page.getByRole("button", { name: "Add customer" }).click();
    const dialog = page.getByRole("dialog", { name: "Add customer" });
    await dialog.getByLabel("Name").fill("E2E Birthday");
    await dialog.getByLabel("Phone").fill(phone);
    await dialog.getByRole("textbox", { name: /^Birthday/ }).fill("05/03/1990");
    await dialog.getByRole("textbox", { name: /^Birthday/ }).press("Tab");
    await dialog.getByRole("button", { name: "Add customer" }).click();
    await expect(dialog).toHaveCount(0);
    await expect(page.getByText("E2E Birthday added.")).toBeVisible();

    const { data } = await testDb()
      .from("customers")
      .select("birthday")
      .eq("phone", phone)
      .single();
    expect(data?.birthday).toBe("1990-03-05");
  });

  test("a row opens a drawer with the profile and the points history", async ({
    page,
  }) => {
    await openCustomers(page);
    await page.getByRole("table").getByRole("button").first().click();
    const drawer = page.getByRole("dialog").last();
    await expect(drawer.getByRole("radio", { name: "Profile" })).toBeChecked();
    await expect(drawer.getByLabel("Name")).toBeVisible();
    await expect(
      drawer.getByRole("textbox", { name: /^Birthday/ }),
    ).toBeVisible();
    await drawer.getByRole("radio", { name: "Points history" }).click();
    await expect(
      drawer.getByRole("columnheader", { name: "Date" }),
    ).toBeVisible();
    await expect(drawer.getByText(/\d{4}-\d{2}-\d{2}/)).toHaveCount(0);
  });

  test("the loyalty tab shows the cashback and warns above 20%", async ({
    page,
  }) => {
    await openCustomers(page);
    await page.getByRole("radio", { name: "Loyalty" }).click();
    await page.getByLabel("Spend for one point").fill("1.00");
    await page.getByLabel("One point is worth").fill("1.00");
    await expect(
      page.getByText("Effective cashback: 100% of spend"),
    ).toBeVisible();
    await expect(page.getByText(/above the usual 20% ceiling/)).toBeVisible();
    await page.getByLabel("Spend for one point").fill("100.00");
    await page.getByLabel("One point is worth").fill("5.00");
    await expect(
      page.getByText("Effective cashback: 5% of spend"),
    ).toBeVisible();
    await expect(page.getByText(/above the usual 20% ceiling/)).toHaveCount(0);
  });
});

test.describe("admin field widths", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("no admin input is wider than 480px at 1366x768", async ({ page }) => {
    test.setTimeout(240_000);
    await page.setViewportSize({ width: 1366, height: 768 });
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    for (const path of [
      "/admin/customers",
      "/admin/menu",
      "/admin/inventory",
      "/admin/purchasing",
      "/admin/expenses",
      "/admin/staff",
      "/admin/floors",
      "/admin/restaurant",
    ]) {
      await page.goto(path);
      await page.waitForLoadState("networkidle");
      const wide = await page.evaluate(() =>
        [
          ...document.querySelectorAll(
            ".staff-body-admin :is(input:not([type=checkbox]):not([type=radio]):not([type=file]):not([type=hidden]), textarea, button[aria-haspopup=listbox])",
          ),
        ]
          .map((el) => Math.round(el.getBoundingClientRect().width))
          .filter((width) => width > 480),
      );
      expect(wide, `${path}: inputs wider than 480px`).toEqual([]);
    }
  });
});
