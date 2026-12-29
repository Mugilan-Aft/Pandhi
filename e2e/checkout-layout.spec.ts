import { expect, test } from "@playwright/test";

import {
  addRegisterItem,
  checkoutDialog,
  chooseTakeaway,
  ensureOpenShift,
  signInStaff,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const viewports = [
  { width: 1366, height: 650 },
  { width: 1366, height: 768 },
  { width: 1920, height: 1080 },
];

test.describe("checkout layout", () => {
  test.skip(!local, NO_TEST_BRANCH);

  for (const viewport of viewports) {
    test(`never scrolls at ${viewport.width}x${viewport.height}`, async ({
      page,
    }) => {
      await page.setViewportSize(viewport);
      await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
      await ensureOpenShift(page);
      await page.goto("/pos");
      await addRegisterItem(page, "dosa");
      await addRegisterItem(page, "lime");
      await page.keyboard.press("Enter");
      const pay = checkoutDialog(page);
      await expect(pay).toBeVisible();

      // No order type is chosen for the cashier, and the reason says so.
      await expect(
        pay
          .getByRole("group", { name: "Order type" })
          .getByRole("button", { pressed: true }),
      ).toHaveCount(0);
      const complete = pay.getByRole("button", {
        name: "Print bill (Enter)",
      });
      await expect(complete).toBeDisabled();
      await expect(pay.getByText("Order type is required")).toBeVisible();

      await chooseTakeaway(page);
      await expect(complete).toBeEnabled();

      // The popup and its shell never scroll; the footer is on screen.
      const sizes = await page.evaluate(() => {
        const root = document.querySelector<HTMLElement>(".pos-checkout");
        const shell = root?.parentElement;
        return root && shell
          ? {
              rootScroll: root.scrollHeight,
              rootClient: root.clientHeight,
              shellScroll: shell.scrollHeight,
              shellClient: shell.clientHeight,
            }
          : null;
      });
      expect(sizes).not.toBeNull();
      expect(sizes?.rootScroll).toBe(sizes?.rootClient);
      expect(sizes?.shellScroll).toBe(sizes?.shellClient);
      for (const name of [/^Back$/, /^Print bill/]) {
        const box = await pay.getByRole("button", { name }).boundingBox();
        expect(box).not.toBeNull();
        expect((box?.y ?? 0) + (box?.height ?? 0)).toBeLessThanOrEqual(
          viewport.height,
        );
      }

      await expect(page).toHaveScreenshot(
        `checkout-${viewport.width}x${viewport.height}.png`,
        { maxDiffPixelRatio: 0.02 },
      );
    });
  }
});
