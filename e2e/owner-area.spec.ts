import { expect, test } from "@playwright/test";

import { signInStaff, staffPassword } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("owner screens ask for the password again", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("after idle time, for pages and for a page left open", async ({
    page,
    context,
  }) => {
    const forget = () => context.clearCookies({ name: "pos-owner-open" });
    const people = page.getByRole("button", { name: "Add person" });
    const password = page.getByLabel("Owner password");

    // The password was typed just now, so nothing is asked.
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/staff");
    await expect(people).toBeVisible();

    // The time is over (the cookie ends by itself after 15 minutes).
    await forget();
    await page.reload();
    await expect(password).toBeVisible();
    await expect(people).toHaveCount(0);
    await password.fill("not-the-password");
    await password.press("Enter");
    await expect(page.getByText("That password is not right.")).toBeVisible();
    await password.fill(staffPassword());
    await password.press("Enter");
    await expect(people).toBeVisible();

    // The other owner screen is open too, and billing never asked.
    await page.goto("/admin/restaurant");
    const save = page.getByRole("button", {
      name: "Test bill printer",
      exact: true,
    });
    await expect(save).toBeVisible();
    await page.goto("/pos");
    await expect(password).toHaveCount(0);

    // A screen left open closes by itself.
    await page.clock.install();
    await page.goto("/admin/staff");
    await expect(people).toBeVisible();
    await page.waitForLoadState("networkidle");
    await forget();
    await page.clock.fastForward("16:00");
    await expect(password).toBeVisible({ timeout: 45_000 });
    await expect(people).toHaveCount(0);
  });
});
