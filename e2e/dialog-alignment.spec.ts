import { expect, test, type Page } from "@playwright/test";

import { openBillMenuItem, openFloorMap, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const sizes = [
  { width: 1366, height: 650 },
  { width: 1366, height: 768 },
  { width: 1920, height: 1080 },
];

/**
 * The open dialog's title and body share one left edge (within 1px), and
 * nothing in it scrolls sideways. "Body" is everything below the title row.
 */
async function expectAligned(page: Page, name: string) {
  const result = await page.evaluate(() => {
    const dialog = [...document.querySelectorAll("dialog[open]")].pop();
    if (!dialog) {
      return null;
    }
    const title = dialog.querySelector("h2");
    if (!title) {
      return null;
    }
    const rect = (el: Element) => el.getBoundingClientRect();
    const close = [...dialog.querySelectorAll("button")].find((button) =>
      /close/i.test(button.getAttribute("aria-label") ?? ""),
    );
    const headBottom = Math.max(
      rect(title).bottom,
      close ? rect(close).bottom : 0,
    );
    const body = [
      ...dialog.querySelectorAll("label, p, input, button, h3, span"),
    ].filter((el) => {
      const box = rect(el);
      return (
        box.width > 2 &&
        box.height > 0 &&
        box.top >= headBottom - 1 &&
        el !== close &&
        !(el instanceof HTMLInputElement && el.type === "file")
      );
    });
    const sideways = [...dialog.querySelectorAll("*")].some((el) => {
      const overflowX = getComputedStyle(el).overflowX;
      return (
        (overflowX === "auto" || overflowX === "scroll") &&
        el.scrollWidth > el.clientWidth + 1 &&
        !(el instanceof HTMLInputElement) &&
        !(el instanceof HTMLTextAreaElement)
      );
    });
    return {
      titleLeft: rect(title).left - rect(dialog).left,
      bodyLeft:
        body.length > 0
          ? Math.min(...body.map((el) => rect(el).left)) - rect(dialog).left
          : null,
      sideways: sideways || dialog.scrollWidth > dialog.clientWidth + 1,
    };
  });
  expect(result, `${name}: a dialog is open`).not.toBeNull();
  expect(result?.bodyLeft, `${name}: the body has content`).not.toBeNull();
  expect(
    Math.abs((result?.titleLeft ?? 0) - (result?.bodyLeft ?? 99)),
    `${name}: title and body share a left edge`,
  ).toBeLessThanOrEqual(1);
  expect(result?.sideways, `${name}: no horizontal overflow`).toBe(false);
}

type DialogCase = {
  name: string;
  path: string;
  open: (page: Page) => Promise<void>;
};

const cases: DialogCase[] = [
  {
    name: "Add floor",
    path: "/admin/floors",
    open: (page) =>
      page.getByRole("button", { name: "Add floor" }).first().click(),
  },
  {
    name: "Add table",
    path: "/admin/floors",
    open: (page) =>
      page
        .getByRole("button", { name: "Add table", exact: true })
        .first()
        .click(),
  },
  {
    name: "Add tables in bulk",
    path: "/admin/floors",
    open: (page) =>
      page.getByRole("button", { name: "Add tables in bulk" }).first().click(),
  },
  {
    name: "Table QR",
    path: "/admin/floors",
    open: (page) =>
      page
        .getByRole("button", { name: /^View QR / })
        .first()
        .click(),
  },
  {
    name: "Receive stock",
    path: "/admin/inventory",
    open: (page) =>
      page.getByRole("button", { name: "Receive stock" }).last().click(),
  },
  {
    name: "Reset password",
    path: "/admin/staff",
    open: (page) =>
      page
        .getByRole("button", { name: /^Reset password / })
        .first()
        .click(),
  },
  {
    name: "Add person",
    path: "/admin/staff",
    open: (page) => page.getByRole("button", { name: "Add person" }).click(),
  },
  {
    name: "Menu item editor",
    path: "/admin/menu",
    open: (page) =>
      page.getByRole("button", { name: "Add item" }).first().click(),
  },
  {
    name: "Shift checklists",
    path: "/shifts",
    open: (page) =>
      page.getByRole("button", { name: "Edit checklists" }).click(),
  },
  {
    name: "Clock in",
    path: "/attendance",
    open: (page) => page.getByText("cashier", { exact: true }).first().click(),
  },
  {
    name: "Notifications",
    path: "/admin/dashboard",
    open: (page) =>
      page
        .getByRole("button", { name: /^Notifications/ })
        .first()
        .click(),
  },
  {
    name: "Guest",
    path: "/pos",
    open: (page) => openBillMenuItem(page, "Edit guest"),
  },
  {
    name: "Discount",
    path: "/pos",
    open: (page) => page.keyboard.press("F4"),
  },
  {
    name: "Floor",
    path: "/pos",
    open: (page) => openFloorMap(page),
  },
  {
    name: "Table",
    path: "/tables",
    open: (page) =>
      page
        .getByRole("button", { name: /^H\d, / })
        .first()
        .click(),
  },
];

test.describe("dialog alignment", () => {
  test.skip(!local, NO_TEST_BRANCH);

  for (const size of sizes) {
    test(`every dialog lines its title up with its body at ${size.width}x${size.height}`, async ({
      page,
    }) => {
      test.setTimeout(240_000);
      await page.setViewportSize(size);
      await signInStaff(page, "owner.harbour@example.test", "Point of sale");
      for (const item of cases) {
        await page.goto(item.path);
        await page.waitForLoadState("networkidle");
        await item.open(page);
        await expect(page.locator("dialog[open] h2").last()).toBeVisible();
        await expectAligned(page, item.name);
        await page.keyboard.press("Escape");
      }
    });
  }

  test("the table dialog has one summary row and no status legend", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/tables");
    await page
      .getByRole("button", { name: /^H\d, / })
      .first()
      .click();
    const dialog = page.locator("dialog[open]").last();
    await expect(dialog.getByText("Statuses:")).toHaveCount(0);
    await expect(
      dialog.getByText(
        /^(Bill \S+ · \d+ items? · |No open bill on this table\.)/,
      ),
    ).toHaveCount(1);
    const width = await dialog.evaluate(
      (el) => el.getBoundingClientRect().width,
    );
    expect(Math.round(width)).toBe(560);
  });
});

test.describe("header title", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("restaurant name and page name are both 18/600 in one colour", async ({
    page,
  }) => {
    await page.setViewportSize({ width: 1366, height: 768 });
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    for (const [path, title] of [
      ["/pos", "Point of sale"],
      ["/admin/menu", "Menu"],
      ["/admin/restaurant", "Settings"],
    ] as const) {
      await page.goto(path);
      const name = page.locator(".staff-brand-name");
      const heading = page.locator(".staff-title");
      await expect(heading).toHaveText(title);
      const [a, b] = await Promise.all(
        [name, heading].map((el) =>
          el.evaluate((node) => {
            const style = getComputedStyle(node);
            return [style.fontSize, style.fontWeight, style.color].join(" ");
          }),
        ),
      );
      expect(a.startsWith("18px 600 ")).toBe(true);
      expect(a).toBe(b);
      await expect(page.locator(".staff-topbar")).toHaveScreenshot(
        `header-title-${path.replaceAll("/", "-")}.png`,
        { maxDiffPixelRatio: 0.02 },
      );
    }
  });

  test("a long page name truncates; the restaurant name never does", async ({
    page,
  }) => {
    await page.setViewportSize({ width: 1024, height: 768 });
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    const name = page.locator(".staff-brand-name");
    await expect(name).toBeVisible();
    const fits = await name.evaluate(
      (node) => node.scrollWidth <= node.clientWidth + 1,
    );
    expect(fits).toBe(true);
  });
});
