import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  ensureOpenShift,
  pressNumpad,
  signInStaff,
  chooseTakeaway,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("checkout keyboard", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("a cash sale with change, typed on the numpad", async ({ page }) => {
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");

    await page.keyboard.press("Enter");
    const pay = checkoutDialog(page);
    await chooseTakeaway(page);
    const received = pay.getByLabel("Amount received");
    // Typing works at once: the amount field has focus.
    await expect(received).toBeFocused();
    await expect(
      pay.getByText("Keyboard or numpad · Enter to print the bill"),
    ).toBeVisible();

    // Numpad digits, the numpad point and Backspace.
    await pressNumpad(page, "200.5");
    await page.keyboard.press("Backspace");
    await page.keyboard.press("Backspace");
    await expect(received).toHaveValue("200");

    // With Num Lock off, a numpad key says so instead of typing.
    await page.keyboard.press("Numpad9");
    await expect(pay.getByText("Num Lock is off")).toBeVisible();
    await expect(received).toHaveValue("200");

    // Change comes from the server.
    await expect(pay.getByText("Balance to return")).toBeVisible();

    // NumpadEnter prints the bill, and once more completes. What was typed
    // stays.
    await page.keyboard.press("NumpadEnter");
    await expect(
      pay.getByRole("button", { name: "Complete payment (Enter)" }),
    ).toBeEnabled();
    await expect(received).toHaveValue("200");
    await page.keyboard.press("NumpadEnter");
    const done = page.getByRole("dialog", { name: "Order complete" });
    await expect(done).toBeVisible();
    await expect(done.getByText("Change to return")).toBeVisible();
  });
});
