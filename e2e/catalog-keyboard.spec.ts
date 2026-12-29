import { expect, test } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("catalog keyboard", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("adds three items using only the keyboard", async ({ page }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    const search = page.getByRole("searchbox", { name: "Search" });
    const lineNames = page.locator(".pos-order-line .pos-line-name");

    // Ctrl+K, type, Enter adds the highlighted first match and clears the
    // search with the cursor still in it.
    await page.keyboard.press("Control+k");
    await expect(search).toBeFocused();
    await expect(async () => {
      await search.fill("lime");
      await expect(page.locator('[data-highlighted="true"]')).toHaveAttribute(
        "aria-label",
        /^Add Lime soda/,
        { timeout: 1_000 },
      );
    }).toPass({ timeout: 15_000 });
    await page.keyboard.press("Enter");
    await expect(search).toHaveValue("");
    await expect(search).toBeFocused();
    await expect(lineNames).toHaveText(["Lime soda"]);

    // Enter again on the same item adds one more to the same line.
    await page.keyboard.type("lime");
    await page.keyboard.press("Enter");
    await expect(lineNames).toHaveText(["Lime soda"]);
    await expect(
      page.getByRole("button", { name: /^Add Lime soda, 2 in order/ }),
    ).toBeVisible();

    // Second item by search.
    await page.keyboard.type("thooku");
    await page.keyboard.press("Enter");
    await expect(lineNames).toHaveText(["Lime soda", "Thooku Biryani"]);

    // Third item with the arrows: down into the grid, right, Enter.
    await page.keyboard.press("ArrowDown");
    await expect(page.locator("[data-catalog-index='0']")).toBeFocused();
    await page.keyboard.press("ArrowRight");
    await expect(page.locator("[data-catalog-index='1']")).toBeFocused();
    const card = page.locator("[data-catalog-index='1']");
    const before = Number(
      /, (\d+) in order$/.exec(
        (await card.getAttribute("aria-label")) ?? "",
      )?.[1] ?? "0",
    );
    await page.keyboard.press("Enter");
    // An item with add-ons opens its dialog; Enter adds it to the bill.
    const addToBill = page.getByRole("button", { name: "Add to bill" });
    if (await addToBill.isVisible()) {
      await page.keyboard.press("Enter");
    }
    await expect(card).toHaveAttribute(
      "aria-label",
      new RegExp(`, ${before + 1} in order$`),
    );

    // Esc returns to an empty search box.
    await page.keyboard.press("Escape");
    await expect(search).toBeFocused();
  });
});
