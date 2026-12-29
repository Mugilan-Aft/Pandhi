import { expect, test, type Locator, type Page } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

type Box = { x: number; y: number; width: number; height: number };

function overlaps(a: Box, b: Box) {
  return (
    a.x < b.x + b.width &&
    b.x < a.x + a.width &&
    a.y < b.y + b.height &&
    b.y < a.y + a.height
  );
}

async function box(locator: Locator): Promise<Box> {
  const found = await locator.boundingBox();
  expect(found).not.toBeNull();
  return found as Box;
}

async function headerBoxes(page: Page) {
  const actions = page.locator(".staff-actions");
  return {
    requests: await box(actions.getByRole("link", { name: /^Requests/ })),
    bell: await box(actions.getByRole("button", { name: /^Notifications/ })),
    account: await box(actions.getByRole("button", { name: /^Account, / })),
  };
}

test.describe("header layout", () => {
  test.skip(!local, NO_TEST_BRANCH);

  for (const width of [1280, 1366, 1920]) {
    test(`requests, bell and account never overlap or clip at ${width}px`, async ({
      page,
    }) => {
      await page.setViewportSize({ width, height: 768 });
      await signInStaff(page, "owner.harbour@example.test", "Point of sale");
      for (const path of ["/pos", "/tables"]) {
        await page.goto(path);
        const boxes = await headerBoxes(page);
        expect(overlaps(boxes.requests, boxes.bell)).toBe(false);
        expect(overlaps(boxes.bell, boxes.account)).toBe(false);
        for (const item of Object.values(boxes)) {
          expect(item.x).toBeGreaterThanOrEqual(0);
          expect(item.y).toBeGreaterThanOrEqual(0);
          expect(item.x + item.width).toBeLessThanOrEqual(width);
        }
        expect(Math.round(boxes.account.width)).toBe(40);
        expect(Math.round(boxes.bell.width)).toBe(40);
        const bar = await box(page.locator(".staff-topbar"));
        expect(Math.round(bar.height)).toBe(64);
        // Any count badge stays inside the window.
        for (const badge of await page.locator(".staff-count-badge").all()) {
          const b = await box(badge);
          expect(b.y).toBeGreaterThanOrEqual(0);
          expect(b.x + b.width).toBeLessThanOrEqual(width);
        }
      }
      await expect(page.locator(".staff-topbar")).toHaveScreenshot(
        `header-${width}.png`,
        { maxDiffPixelRatio: 0.02 },
      );
    });
  }

  test("the account menu shows who is signed in and closes on Esc", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.getByRole("button", { name: /^Account, / }).click();
    await expect(page.getByText("owner.harbour@example.test")).toBeVisible();
    await expect(
      page.getByRole("menuitem", { name: "Switch cashier" }),
    ).toBeVisible();
    await expect(
      page.getByRole("menuitem", { name: "Sign out" }),
    ).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(page.getByRole("menuitem", { name: "Sign out" })).toHaveCount(
      0,
    );
  });
});
