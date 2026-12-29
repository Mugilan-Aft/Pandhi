import { expect, type Page } from "@playwright/test";

import { e2eEnv } from "./test-env";

export { testDb } from "./db";

/** Test logins on the e2e branch share one per-branch password from .env.e2e. */
export function staffPassword(): string {
  const env = e2eEnv();
  if (!env) {
    throw new Error("No Neon test branch configured (.env.e2e)");
  }
  return env.E2E_STAFF_PASSWORD;
}

export async function signInStaff(
  page: Page,
  email: string,
  expectedHeading: string,
) {
  await page.goto("/login");
  await page.getByLabel("Email").fill(email);
  await page.getByLabel("Password").fill(staffPassword());
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(
    page.getByRole("heading", { name: expectedHeading, level: 1 }),
  ).toBeVisible();
}

export async function ensureOpenShift(page: Page) {
  await page.goto("/shifts");
  await expect(
    page.getByRole("heading", { name: "Shift", level: 1 }),
  ).toBeVisible();
  const openButton = page.getByRole("button", { name: "Open shift" });
  if (await openButton.isVisible()) {
    const checkboxes = page.getByRole("checkbox");
    const count = await checkboxes.count();
    for (let i = 0; i < count; i += 1) {
      const box = checkboxes.nth(i);
      await expect(async () => {
        if (!(await box.isChecked())) {
          await box.click();
        }
        await expect(box).toBeChecked({ timeout: 1_500 });
      }).toPass({ timeout: 10_000 });
    }
    await expect(openButton).toBeEnabled();
    await openButton.click();
    await expect(
      page.getByRole("button", { name: "Close shift" }),
    ).toBeVisible();
  }
}

/** The single checkout popup (new order, or settling an open bill). */
export function checkoutDialog(page: Page) {
  return page.getByRole("dialog", { name: /^(Checkout|Settle bill)/ });
}

/** Seats the guest in the AC room at the first free table. */
export async function chooseAcTable(page: Page) {
  const checkout = checkoutDialog(page);
  await checkout.getByRole("button", { name: "AC", exact: true }).click();
  await checkout
    .getByRole("radiogroup", { name: /^Table in / })
    .first()
    .getByRole("radio")
    .first()
    .click();
}

/** The AC / Non-AC / Takeaway toggle buttons in the checkout popup. */
export function orderTypeButton(
  page: Page,
  name: "AC" | "Non-AC" | "Takeaway",
) {
  return checkoutDialog(page)
    .getByRole("group", { name: "Order type" })
    .getByRole("button", { name, exact: true });
}

/** Checkout asks for the order type every time; picks Takeaway. */
export async function chooseTakeaway(page: Page) {
  await orderTypeButton(page, "Takeaway").click();
}

/** Non-AC: dine-in with no table and no room needed. */
export async function chooseNonAc(page: Page) {
  await orderTypeButton(page, "Non-AC").click();
}

/**
 * Step 1 of checkout: saves the order and prints the bill with the amount
 * due. Ends when the payment can be taken.
 */
export async function printBill(page: Page) {
  const pay = checkoutDialog(page);
  await pay.getByRole("button", { name: "Print bill (Enter)" }).click();
  await expect(
    pay.getByRole("button", { name: "Complete payment (Enter)" }),
  ).toBeVisible();
}

/** Both steps: print the bill, then take the payment. */
export async function printAndPay(page: Page) {
  await printBill(page);
  await checkoutDialog(page)
    .getByRole("button", { name: "Complete payment (Enter)" })
    .click();
}

/** The bill number from the "Order complete" popup. */
export async function completedBillNo(page: Page) {
  const done = page.getByRole("dialog", { name: "Order complete" });
  const text = (await done.getByText(/^Bill HC\//).textContent()) ?? "";
  return /HC\/\d{4}-\d{2}\/\d{6}/.exec(text)?.[0] ?? "";
}

/** Runs an entry from the register's "More bill actions" menu. */
export async function openBillMenuItem(page: Page, name: string) {
  // A click before the page hydrates opens nothing: try again.
  const item = page.getByRole("menuitem", { name });
  await expect(async () => {
    if (!(await item.isVisible())) {
      await page.getByRole("button", { name: "More bill actions" }).click();
    }
    await expect(item).toBeVisible({ timeout: 2_000 });
  }).toPass({ timeout: 15_000 });
  await item.click();
}

export async function openFloorMap(page: Page) {
  const floorDialog = page.getByRole("dialog", { name: "Floor" });
  await expect(async () => {
    if (!(await floorDialog.isVisible())) {
      await openBillMenuItem(page, "Floor map");
    }
    await expect(floorDialog).toBeVisible({ timeout: 2_000 });
  }).toPass({ timeout: 15_000 });
}

/** Adds one item from the register search, taking the first variant. */
export async function addRegisterItem(page: Page, query: string) {
  // Typing before the page hydrates is lost, and Enter would then add the
  // first item of the whole menu. Wait until the list is filtered.
  const search = page.getByLabel("Search");
  await expect(async () => {
    await search.fill(query);
    await expect(page.getByRole("button", { name: /^Add / })).toHaveCount(1, {
      timeout: 1_000,
    });
  }).toPass({ timeout: 15_000 });
  await search.press("Enter");
  // Enter adds a plain item at once and clears the search; an item with
  // add-ons opens its dialog first.
  const addToBill = page.getByRole("button", { name: "Add to bill" });
  await expect(async () => {
    const dialogOpen = await addToBill.isVisible();
    const cleared = (await search.inputValue()) === "";
    expect(dialogOpen || cleared).toBe(true);
  }).toPass({ timeout: 10_000 });
  if (await addToBill.isVisible()) {
    await page.keyboard.press("Enter");
    await expect(addToBill).toBeHidden();
  }
}

/** Counts print requests, so a test can tell auto print from a manual one. */
export async function trackPrints(page: Page) {
  await page.addInitScript(() => {
    const tracked = window as Window & { __prints?: number };
    tracked.__prints = 0;
    window.print = () => {};
    window.addEventListener("pos-print", () => {
      tracked.__prints = (tracked.__prints ?? 0) + 1;
    });
  });
}

export function printCount(page: Page) {
  return page.evaluate(
    () => (window as Window & { __prints?: number }).__prints ?? 0,
  );
}

/**
 * Chooses a discount in the picker. Quick choices are the most used rules,
 * so a rule outside them is reached through More.
 */
export async function chooseDiscount(page: Page, name: string) {
  const picker = page.getByRole("dialog", { name: "Discount" });
  await expect(picker).toBeVisible();
  const choice = picker.getByRole("button", {
    name: new RegExp(`^${name}(,|$)`),
  });
  if (!(await choice.isVisible())) {
    await picker.getByRole("button", { name: "More", exact: true }).click();
  }
  await choice.click();
  await expect(picker).toBeHidden();
}

const numpadVirtualKey: Record<string, number> = {
  "0": 96,
  "1": 97,
  "2": 98,
  "3": 99,
  "4": 100,
  "5": 101,
  "6": 102,
  "7": 103,
  "8": 104,
  "9": 105,
  ".": 110,
};

/**
 * Presses numpad keys with Num Lock on. Playwright's own "Numpad1" acts as
 * if Num Lock were off (it sends End), so the keys go through CDP with the
 * numpad code and the digit as text.
 */
export async function pressNumpad(page: Page, keys: string) {
  const cdp = await page.context().newCDPSession(page);
  for (const key of keys) {
    const code = key === "." ? "NumpadDecimal" : `Numpad${key}`;
    const base = {
      key,
      code,
      windowsVirtualKeyCode: numpadVirtualKey[key],
      location: 3,
    };
    await cdp.send("Input.dispatchKeyEvent", {
      ...base,
      type: "keyDown",
      text: key,
    });
    await cdp.send("Input.dispatchKeyEvent", { ...base, type: "keyUp" });
  }
  await cdp.detach();
}
