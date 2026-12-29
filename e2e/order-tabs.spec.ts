import { expect, test, type Page } from "@playwright/test";

import {
  addRegisterItem,
  chooseTakeaway,
  ensureOpenShift,
  printAndPay,
  signInStaff,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

function tab(page: Page, name: string) {
  return page
    .getByRole("group", { name: "Open orders" })
    .getByRole("button", { name, exact: true });
}

test.describe("workspace tabs", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("three tabs keep their own carts; paying the second leaves the others", async ({
    page,
  }) => {
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    const lineNames = page.locator(".pos-order-line .pos-line-name");
    const search = page.getByPlaceholder(/Search products/);

    // Order 1: a lime soda, and the search box left at "lime".
    await addRegisterItem(page, "lime");
    await search.fill("lime");
    await expect(tab(page, "Order 1, 1 item")).toBeVisible();

    // F2 opens Order 2: a Thooku Biryani.
    await page.keyboard.press("F2");
    await expect(tab(page, "Order 2, 0 items")).toHaveAttribute(
      "aria-current",
      "true",
    );
    await expect(search).toHaveValue("");
    await addRegisterItem(page, "thooku");
    await expect(lineNames).toHaveText(["Thooku Biryani"]);

    // The + button opens Order 3: a masala dosa.
    await page
      .getByRole("group", { name: "Open orders" })
      .getByRole("button", { name: "New order (F2)" })
      .click();
    await addRegisterItem(page, "dosa");
    await expect(lineNames).toHaveText(["Masala dosa"]);

    // Alt+1 brings back Order 1's cart and its search text.
    await page.keyboard.press("Alt+1");
    await expect(lineNames).toHaveText(["Lime soda"]);
    await expect(search).toHaveValue("lime");

    // Pay the second tab.
    await page.keyboard.press("Alt+2");
    await expect(lineNames).toHaveText(["Thooku Biryani"]);
    await page.keyboard.press("Enter");
    await chooseTakeaway(page);
    await printAndPay(page);
    await expect(
      page.getByRole("dialog", { name: "Order complete" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "New order (Enter)" }).click();

    // Only the paid tab is empty.
    await expect(tab(page, "Order 1, 1 item")).toBeVisible();
    await expect(tab(page, "Order 2, 0 items")).toBeVisible();
    await expect(tab(page, "Order 3, 1 item")).toBeVisible();
    await page.keyboard.press("Alt+3");
    await expect(lineNames).toHaveText(["Masala dosa"]);

    // Tabs survive a reload.
    await page.reload();
    await expect(tab(page, "Order 1, 1 item")).toBeVisible();

    // Alt+W on an empty tab closes it at once; one with items asks first.
    await tab(page, "Order 2, 0 items").click();
    await page.keyboard.press("Alt+w");
    await expect(tab(page, "Order 2, 0 items")).toHaveCount(0);
    await page
      .getByRole("group", { name: "Open orders" })
      .getByRole("button", { name: /^Close Order 3, 1 item/ })
      .click();
    await page
      .getByRole("button", { name: "Close order", exact: true })
      .click();
    await expect(tab(page, "Order 3, 1 item")).toHaveCount(0);

    // Right-click offers Close and Close others.
    await tab(page, "Order 1, 1 item").click({ button: "right" });
    await expect(page.getByRole("menuitem", { name: "Close" })).toBeVisible();
    await expect(
      page.getByRole("menuitem", { name: "Close others" }),
    ).toBeVisible();
    await page.keyboard.press("Escape");
  });
});
