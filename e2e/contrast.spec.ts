import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

/** Every page an owner works on, checked at the laptop size. */
const pages = [
  "/pos",
  "/tables",
  "/admin/menu",
  "/admin/inventory",
  "/admin/reports",
  "/admin/restaurant",
  "/admin/dashboard",
  "/admin/customers",
  "/admin/staff",
  "/admin/floors",
  "/admin/expenses",
  "/admin/purchasing",
  "/admin/audit",
  "/shifts",
];

test.describe("text contrast", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("text meets 4.5:1 on every staff page at 1366x768", async ({ page }) => {
    test.setTimeout(240_000);
    await page.setViewportSize({ width: 1366, height: 768 });
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    const failures: string[] = [];
    for (const path of pages) {
      await page.goto(path);
      await page.waitForLoadState("networkidle");
      const results = await new AxeBuilder({ page })
        .withRules(["color-contrast"])
        .analyze();
      for (const violation of results.violations) {
        for (const node of violation.nodes) {
          failures.push(
            `${path}: ${node.target.join(" ")} ${node.failureSummary ?? ""}`,
          );
        }
      }
    }
    expect(failures).toEqual([]);
  });
});
