import { expect, test, type Locator } from "@playwright/test";

import { addRegisterItem, checkoutDialog, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

function paise(text: string) {
  return Math.round(Number(text.replace(/[^0-9.]/g, "")) * 100);
}

async function amounts(locator: Locator) {
  return (await locator.allInnerTexts()).map(paise);
}

test.describe("line price display", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("cart and checkout lines show pre-tax amounts that add up to the subtotal", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");

    // A taxed item: the card price and the cart line price are the same.
    const card = page.getByRole("button", { name: /^Add 65 Biryani/ });
    const cardPrice = paise(
      (await card.innerText()).match(/₹[\d,.]+/)?.[0] ?? "",
    );
    await addRegisterItem(page, "65 Biryani");
    await addRegisterItem(page, "Lime soda");

    const cartPrices = page.locator(".pos-order-line .pos-line-price");
    await expect(cartPrices).toHaveCount(2);
    await expect(page.getByText(/^CGST/)).toBeVisible();
    expect(await amounts(cartPrices)).toContain(cardPrice);

    const subtotalRow = page
      .locator(".pos-row")
      .filter({ hasText: "Subtotal" })
      .first();
    const subtotal = paise(await subtotalRow.innerText());
    const cartSum = (await amounts(cartPrices)).reduce((a, b) => a + b, 0);
    expect(cartSum).toBe(subtotal);

    // Checkout bill summary: the same lines, the same subtotal.
    await page.keyboard.press("Enter");
    const dialog = checkoutDialog(page);
    const itemRows = dialog
      .getByRole("group", { name: "Bill items" })
      .locator(".pos-row");
    await expect(itemRows).toHaveCount(2);
    const checkoutSum = (await itemRows.allInnerTexts())
      .map((row) => paise(row.match(/₹[\d,.]+$/m)?.[0] ?? ""))
      .reduce((a, b) => a + b, 0);
    const checkoutSubtotal = paise(
      await dialog
        .locator(".pos-row")
        .filter({ hasText: "Subtotal" })
        .innerText(),
    );
    expect(checkoutSum).toBe(checkoutSubtotal);
    expect(checkoutSubtotal).toBe(subtotal);
  });
});
