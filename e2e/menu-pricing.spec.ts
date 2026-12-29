import { expect, test } from "@playwright/test";

import { staffPassword } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const tinyPngBase64 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";

test.describe("menu items management", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("adds an item with price and image in under 8 clicks, toggles 86, and reveals bulk actions", async ({
    page,
  }) => {
    await page.goto("/login");
    await page.getByLabel("Email").fill("manager.harbour@example.test");
    await page.getByLabel("Password").fill(staffPassword());
    await page.getByRole("button", { name: "Sign in" }).click();
    await expect(
      page.getByRole("heading", { name: "Point of sale" }),
    ).toBeVisible();

    await page.goto("/admin/menu");
    await expect(page.getByRole("heading", { name: "Menu" })).toBeVisible();
    await expect(
      page
        .getByText("Masala dosa", { exact: true })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();

    const startedAt = Date.now();
    let clicks = 0;

    // 1. Open drawer
    await expect(async () => {
      if (!(await page.getByLabel("Item name").isVisible())) {
        await page.getByRole("button", { name: "Add item" }).click();
      }
      await expect(page.getByLabel("Item name")).toBeVisible({
        timeout: 2_000,
      });
    }).toPass({ timeout: 15_000 });
    clicks += 1;

    // 2. Fill name
    await page.getByLabel("Item name").click();
    clicks += 1;
    await page.getByLabel("Item name").fill("Filter coffee");

    // 3. Fill price
    await page.getByLabel("Price").click();
    clicks += 1;
    await page.getByLabel("Price").fill("45.00");

    // 4. Attach image in dropzone
    await page
      .getByRole("dialog", { name: "Add item" })
      .locator('input[type="file"]')
      .setInputFiles({
        name: "coffee.png",
        mimeType: "image/png",
        buffer: Buffer.from(tinyPngBase64, "base64"),
      });
    clicks += 1;

    // 5. Save item + default variant + image in one action
    await page.getByRole("button", { name: "Save" }).click();
    clicks += 1;

    await expect(
      page
        .getByText("Filter coffee", { exact: true })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();
    expect(clicks).toBeLessThan(8);
    expect(Date.now() - startedAt).toBeLessThan(30_000);

    // Inline 86 switch in one click
    const availSwitch = page
      .getByRole("switch", {
        name: "Available Filter coffee",
      })
      .filter({ visible: true })
      .first();
    await expect(availSwitch).toBeChecked();
    await availSwitch.click();
    await expect(availSwitch).not.toBeChecked();

    // Bulk action bar appears when a row is selected
    await page
      .getByRole("checkbox", { name: "Select Filter coffee" })
      .filter({ visible: true })
      .first()
      .click();
    await expect(
      page.getByRole("button", { name: "Mark unavailable" }),
    ).toBeVisible();
    await expect(
      page.getByRole("button", { name: "Apply category" }),
    ).toBeVisible();
    await expect(
      page.getByRole("button", { name: "Apply price change" }),
    ).toBeVisible();
  });
});
