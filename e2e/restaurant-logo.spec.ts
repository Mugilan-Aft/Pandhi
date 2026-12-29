import { expect, test, type Page } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

/** A plain PNG of the given size, drawn in the page. */
async function png(page: Page, width: number, height: number, color: string) {
  const base64 = await page.evaluate(
    ([w, h, fill]) => {
      const canvas = document.createElement("canvas");
      canvas.width = w;
      canvas.height = h;
      const context = canvas.getContext("2d");
      if (context) {
        context.fillStyle = fill;
        context.fillRect(0, 0, w, h);
      }
      return canvas.toDataURL("image/png").split(",")[1] ?? "";
    },
    [width, height, color] as const,
  );
  return Buffer.from(base64, "base64");
}

test.describe("shop logo", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("upload, replace and remove; the header follows without a reload", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/restaurant");
    await expect(
      page.getByRole("heading", { name: "Shop logo" }),
    ).toBeVisible();
    const headerLogo = page.locator(".staff-topbar .shop-logo img");
    const input = page.locator('input[type="file"]');

    // Too small: refused before anything is uploaded.
    await input.setInputFiles({
      name: "small.png",
      mimeType: "image/png",
      buffer: await png(page, 100, 100, "#c2410c"),
    });
    await expect(page.getByText(/at least 128 × 128 pixels/)).toBeVisible();

    // A wide image is cropped square, previewed, then saved.
    await input.setInputFiles({
      name: "wide.png",
      mimeType: "image/png",
      buffer: await png(page, 300, 200, "#c2410c"),
    });
    await expect(page.getByText("Preview")).toBeVisible();
    await page.getByRole("button", { name: "Save logo" }).click();
    await expect(page.getByText("Logo saved.")).toBeVisible();
    await expect(headerLogo).toHaveAttribute(
      "src",
      /\/menu\/.+\/logo-\d+\.png$/,
    );
    const first = await headerLogo.getAttribute("src");

    // Replace: a new file name, so no stale cached logo.
    await page.locator('input[type="file"]').setInputFiles({
      name: "square.png",
      mimeType: "image/png",
      buffer: await png(page, 600, 600, "#15803d"),
    });
    await page.getByRole("button", { name: "Save logo" }).click();
    await expect(page.getByText("Logo saved.")).toBeVisible();
    await expect(headerLogo).not.toHaveAttribute("src", first ?? "");

    // Remove: the first letter of the name shows again.
    await page.getByRole("button", { name: "Remove" }).click();
    await expect(page.getByText(/Logo removed/)).toBeVisible();
    await expect(headerLogo).toHaveCount(0);

    // The changes are in the audit log.
    await page.goto("/admin/audit");
    await expect(page.getByText("Shop logo removed").first()).toBeVisible();
  });
});
