import { expect, test } from "@playwright/test";

import { testDb, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const HARBOUR_ID = "11111111-1111-4111-8111-111111111111";

test.describe("restaurant profile", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("the owner edits the bill header, malformed GSTIN and FSSAI are refused, and a cashier is kept out", async ({
    browser,
  }) => {
    const { data: shop } = await testDb()
      .from("restaurants")
      .select("name, gstin, fssai_no")
      .eq("id", HARBOUR_ID)
      .single();

    const ownerContext = await browser.newContext();
    const owner = await ownerContext.newPage();
    await signInStaff(owner, "owner.harbour@example.test", "Point of sale");
    await owner.goto("/admin/restaurant");
    await expect(
      owner.getByRole("heading", { name: "Restaurant profile", level: 1 }),
    ).toBeVisible();
    await expect(owner.getByRole("textbox", { name: /^Name/ })).toHaveValue(
      shop?.name ?? "",
    );

    // Nothing is saved while a field is wrong.
    await owner.getByRole("textbox", { name: /^GSTIN/ }).fill("NOT-A-GSTIN");
    await owner
      .getByRole("textbox", { name: /^FSSAI licence number/ })
      .fill("1234");
    await owner.getByRole("button", { name: "Save profile" }).click();
    await expect(owner.getByText("Fix the fields marked below.")).toBeVisible();
    await expect(
      owner.getByText(/Enter a valid 15-character GSTIN/).first(),
    ).toBeVisible();
    await expect(
      owner.getByText("Enter the 14-digit FSSAI licence number.").first(),
    ).toBeVisible();
    const { data: after } = await testDb()
      .from("restaurants")
      .select("name, gstin, fssai_no")
      .eq("id", HARBOUR_ID)
      .single();
    expect(after).toEqual(shop);
    await ownerContext.close();

    const cashierContext = await browser.newContext();
    const cashier = await cashierContext.newPage();
    await signInStaff(cashier, "cashier.harbour@example.test", "Point of sale");
    // The account menu holds only account actions, never settings.
    await cashier
      .getByRole("button", { name: /^Account, .*, Cashier$/ })
      .click();
    await expect(
      cashier.getByRole("menuitem", { name: "Sign out" }),
    ).toBeVisible();
    await expect(
      cashier.getByRole("menuitem", { name: /Settings/ }),
    ).toHaveCount(0);
    await cashier.keyboard.press("Escape");
    await cashier.goto("/admin/restaurant");
    await expect(cashier.getByRole("textbox", { name: /^GSTIN/ })).toHaveCount(
      0,
    );
    await cashierContext.close();
  });
});
