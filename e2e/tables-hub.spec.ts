import { expect, test } from "@playwright/test";

import { openFloorMap, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("tables hub page", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("manages the floor and customer requests from /tables and links from POS floor map", async ({
    browser,
  }) => {
    const captainContext = await browser.newContext();
    const guestContext = await browser.newContext();
    const staffContext = await browser.newContext();

    const captain = await captainContext.newPage();
    const guest = await guestContext.newPage();
    const cashier = await staffContext.newPage();

    // 1. Cashier navigates via POS Floor map -> "Manage in Tables" link and sidebar "Tables" link.
    await signInStaff(cashier, "cashier.harbour@example.test", "Point of sale");
    await expect(cashier.getByRole("link", { name: "Tables" })).toHaveAttribute(
      "href",
      "/tables",
    );
    await openFloorMap(cashier);
    const floorDialog = cashier.getByRole("dialog", { name: "Floor" });
    await expect(
      floorDialog.getByRole("link", { name: "Manage in Tables" }),
    ).toHaveAttribute("href", "/tables");
    await floorDialog.getByRole("link", { name: "Manage in Tables" }).click();
    await expect(
      cashier.getByRole("heading", { name: "Tables", level: 1 }),
    ).toBeVisible();
    await expect(
      cashier.getByRole("link", { name: "Manage tables" }),
    ).toHaveCount(0);

    // 2. Tables has two sections, Floor and Requests; bookings are gone.
    const sectionTabs = cashier.getByRole("radiogroup", {
      name: "Tables workspace sections",
    });
    await expect(
      sectionTabs.getByRole("radio", { name: "Floor", exact: true }),
    ).toBeVisible();
    await expect(
      sectionTabs.getByRole("radio", { name: /^Requests/ }),
    ).toBeVisible();
    await expect(sectionTabs.getByRole("radio")).toHaveCount(2);
    await expect(
      cashier.getByRole("button", { name: "New reservation" }),
    ).toHaveCount(0);
    await expect(cashier.getByText("Reserved", { exact: true })).toHaveCount(0);

    // 4. Customer QR request -> Requests tab (oldest first, Acknowledge / Done, header link replaces popup).
    await signInStaff(captain, "captain.harbour@example.test", "Tables");
    await guest.goto("/t/harbour-table-1");
    await expect(guest.getByRole("heading", { name: "H1" })).toBeVisible();
    await guest.getByRole("button", { name: "Call staff" }).click();
    await expect(guest.getByText("Staff have been called.")).toBeVisible();

    // Clicking Requests in the header goes directly to /tables?tab=requests (no header popup dialog).
    await captain
      .getByRole("link", { name: /Requests/ })
      .first()
      .click();
    await expect(captain).toHaveURL(/\/tables\?tab=requests/);

    const doneButtons = captain.getByRole("button", {
      name: "Done H1 Call staff",
    });
    await expect(doneButtons.last()).toBeVisible();
    const initialDoneCount = await doneButtons.count();

    const ackButton = captain
      .getByRole("button", {
        name: "Acknowledge H1 Call staff",
        disabled: false,
      })
      .last();
    await expect(ackButton).toBeVisible();
    await expect(captain.getByText(/Waited \d+(s|m)/).first()).toBeVisible();
    await ackButton.click();
    await expect(captain.getByText("Acknowledged").last()).toBeVisible();

    await doneButtons.last().click();
    await expect(doneButtons).toHaveCount(initialDoneCount - 1);

    await captainContext.close();
    await guestContext.close();
    await staffContext.close();
  });
});
