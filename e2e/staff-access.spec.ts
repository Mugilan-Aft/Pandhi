import { expect, test } from "@playwright/test";

import { staffPassword } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("staff access", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("shows an expired session message on login when reason=expired", async ({
    page,
  }) => {
    await page.goto("/login?reason=expired");
    await expect(
      page.getByText("Your session expired. Sign in again."),
    ).toBeVisible();
  });

  test("a cashier cannot open admin by URL", async ({ page }) => {
    await page.goto("/login");
    await page.getByLabel("Email").fill("cashier.harbour@example.test");
    await page.getByLabel("Password").fill(staffPassword());
    await page.getByRole("button", { name: "Sign in" }).click();
    await expect(
      page.getByRole("heading", { name: "Point of sale" }),
    ).toBeVisible();

    await page.goto("/admin");
    await expect(
      page.getByRole("heading", { name: "Not allowed" }),
    ).toBeVisible();
    await expect(
      page.getByRole("link", { name: "Go to my home page" }),
    ).toHaveAttribute("href", "/pos");
    await expect(page.getByRole("heading", { name: "Admin" })).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Admin" })).toHaveCount(0);

    await page.goto("/admin/staff");
    await expect(
      page.getByRole("heading", { name: "Not allowed" }),
    ).toBeVisible();
  });

  test("a kitchen user lands on Attendance and gets Not allowed on blocked routes", async ({
    page,
  }) => {
    await page.goto("/login");
    await page.getByLabel("Email").fill("kitchen.harbour@example.test");
    await page.getByLabel("Password").fill(staffPassword());
    await page.getByRole("button", { name: "Sign in" }).click();
    await expect(
      page.getByRole("heading", { name: "Attendance", level: 1 }),
    ).toBeVisible();
    await expect(page.getByRole("link", { name: "Kitchen" })).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Attendance" })).toBeVisible();
    await expect(page.getByRole("link", { name: "POS" })).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Captain" })).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Admin" })).toHaveCount(0);

    // The removed kitchen display opens the user's home.
    await page.goto("/kds");
    await expect(page).toHaveURL(/\/attendance$/);

    await page.goto("/pos");
    await expect(
      page.getByRole("heading", { name: "Not allowed" }),
    ).toBeVisible();
    await expect(
      page.getByRole("link", { name: "Go to my home page" }),
    ).toHaveAttribute("href", "/attendance");
    await page.goto("/admin");
    await expect(
      page.getByRole("heading", { name: "Not allowed" }),
    ).toBeVisible();
  });
});
