import { expect, test } from "@playwright/test";

import { openBillMenuItem, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.use({ viewport: { width: 1366, height: 768 } });

test.skip(!local, NO_TEST_BRANCH);

test("staff screens match the shared design", async ({ page, context }) => {
  await context.clearCookies();
  await signInStaff(page, "owner.harbour@example.test", "Point of sale");

  await expect(page.getByLabel("Search")).toBeVisible();
  await expect(page).toHaveScreenshot("pos-light.png", {
    fullPage: true,
    animations: "disabled",
    mask: [page.getByText(/Total:/)],
  });

  await openBillMenuItem(page, "Floor map");
  await expect(
    page.getByRole("heading", { name: "Floor", level: 2 }),
  ).toBeVisible();
  await expect(page).toHaveScreenshot("floor-map-light.png", {
    fullPage: true,
    animations: "disabled",
    mask: [page.getByText(/Total:/)],
  });

  await page.goto("/admin/dashboard");
  await expect(
    page.getByRole("heading", { name: "Dashboard", level: 1 }),
  ).toBeVisible();
  await expect(page).toHaveScreenshot("dashboard-light.png", {
    fullPage: true,
    animations: "disabled",
    mask: [page.getByText(/Total:/)],
  });

  const origin = new URL(page.url()).origin;
  await context.addCookies([
    {
      name: "pos-theme",
      value: "light",
      url: origin,
    },
  ]);
  await page.goto("/tables");
  await expect(
    page.getByRole("heading", { name: "Tables", level: 1 }),
  ).toBeVisible();
  await page.getByRole("button", { name: /Owner Annamithra/ }).click();
  await expect(page.getByText("Use dark theme")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page).toHaveScreenshot("tables-light.png", {
    fullPage: true,
    animations: "disabled",
    mask: [page.getByText(/Total:/)],
  });

  await context.addCookies([
    {
      name: "pos-theme",
      value: "dark",
      url: origin,
    },
  ]);
  await page.goto("/tables");
  await expect(
    page.getByRole("heading", { name: "Tables", level: 1 }),
  ).toBeVisible();
  await page.getByRole("button", { name: /Owner Annamithra/ }).click();
  await expect(page.getByText("Use light theme")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page).toHaveScreenshot("tables-dark.png", {
    fullPage: true,
    animations: "disabled",
    mask: [page.getByText(/Total:/)],
  });
});
