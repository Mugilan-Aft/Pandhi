import { expect, test, type Page } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

/** Minutes to keep two tabs busy; 10 by default (docs/auth-sessions.md). */
const minutes = Number(process.env.SESSION_SOAK_MINUTES ?? 10);
const pages = ["/pos", "/tables", "/admin/reports", "/admin/menu"];

test.describe("session stability", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test(`two tabs stay signed in for ${minutes} minutes`, async ({
    browser,
  }) => {
    test.setTimeout((minutes + 3) * 60_000);
    const context = await browser.newContext();
    const first = await context.newPage();
    await signInStaff(first, "owner.harbour@example.test", "Point of sale");
    const second = await context.newPage();
    await second.goto("/tables");

    const loginVisits: string[] = [];
    const watch = (page: Page, name: string) =>
      page.on("framenavigated", (frame) => {
        if (
          frame === page.mainFrame() &&
          new URL(frame.url()).pathname === "/login"
        ) {
          loginVisits.push(`${name} at ${new Date().toISOString()}`);
        }
      });
    watch(first, "tab 1");
    watch(second, "tab 2");

    const end = Date.now() + minutes * 60_000;
    let step = 0;
    while (Date.now() < end) {
      const tab = step % 2 === 0 ? first : second;
      await tab.goto(pages[step % pages.length] ?? "/pos");
      await tab.waitForTimeout(20_000);
      step += 1;
    }
    expect(loginVisits).toEqual([]);
    await context.close();
  });
});
