import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  ensureOpenShift,
  signInStaff,
  staffPassword,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const CASHIER = "cashier.harbour@example.test";

test.describe("changing the cashier", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("by signing out and in, without losing an open order", async ({
    page,
  }) => {
    test.setTimeout(120_000);
    // 1. Nothing on the page asks for a PIN.
    await page.goto("/login");
    await expect(page.getByLabel("Email")).toBeFocused();
    await expect(page.getByText(/\bPIN\b/)).toHaveCount(0);

    // 2. A cashier leaves with an order that is not billed yet.
    await signInStaff(page, CASHIER, "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.getByRole("button", { name: "Sign out" }).first().click();
    const question = page.getByRole("alertdialog");
    await expect(question).toContainText("You have 1 open order");
    await question.getByRole("button", { name: "Sign out" }).click();

    // 3. The email is remembered, so only the password is typed.
    const email = page.getByLabel("Email");
    const password = page.getByLabel("Password");
    await expect(email).toHaveValue(CASHIER);
    await expect(password).toBeFocused();
    await password.fill("not-the-password");
    await password.press("Enter");
    await expect(
      page.getByText("Email or password is incorrect.").first(),
    ).toBeVisible();

    // 4. Another person does not see that order.
    await email.fill("manager.harbour@example.test");
    await password.fill(staffPassword());
    await password.press("Enter");
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();
    await expect(page.getByText("No items yet.")).toBeVisible();
    await page.getByRole("button", { name: "Sign out" }).first().click();

    // 5. The first cashier finds it again.
    await expect(email).toHaveValue("manager.harbour@example.test");
    await signInStaff(page, CASHIER, "Point of sale");
    await expect(
      page.locator(".pos-bill").getByText("Lime soda").first(),
    ).toBeVisible();
  });
});
