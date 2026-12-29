import { expect, test } from "@playwright/test";

import { openFloorMap, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("floor realtime", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("two browsers share a table and recover without a reload", async ({
    browser,
  }) => {
    const left = await browser.newContext();
    const right = await browser.newContext();
    const manager = await left.newPage();
    const other = await right.newPage();

    await signInStaff(manager, "manager.harbour@example.test", "Point of sale");
    await signInStaff(other, "cashier.harbour@example.test", "Point of sale");

    await openFloorMap(manager);
    await openFloorMap(other);
    await expect(other.getByText("Reconnecting", { exact: true })).toBeHidden();
    await expect(
      other.getByText(
        "No internet. Bills cannot be saved. Your current order is kept on this computer.",
      ),
    ).toBeHidden();

    await manager.getByRole("button", { name: /^H2, / }).click();
    const h2Dialog = manager.getByRole("dialog", { name: /^H2\b/ });
    await expect(h2Dialog).toBeVisible();
    // Delete is folded away under More actions.
    const openMoreActions = async () => {
      const button = manager.getByRole("button", { name: "Delete" });
      if (!(await button.isVisible())) {
        await h2Dialog.getByText("More actions").click();
      }
    };
    if (
      !(await manager
        .getByRole("heading", { name: /^H2\s*Free$/, level: 2 })
        .isVisible())
    ) {
      await openMoreActions();
      await manager.getByRole("button", { name: "Delete" }).click();
      const dialog = manager
        .getByRole("dialog", { name: "Delete" })
        .filter({ visible: true });
      // The listed reason is enough: no PIN is asked.
      await expect(dialog.getByLabel(/PIN/)).toHaveCount(0);
      await dialog.getByRole("button", { name: "Delete" }).click();
      await expect(
        manager.getByText("Recorded in the audit log."),
      ).toBeVisible();
      await expect(
        manager.getByRole("button", { name: "Open bill" }),
      ).toBeVisible();
    }

    await manager.getByRole("button", { name: "Open bill" }).click();
    await expect(
      other.getByRole("button", { name: "H2, Occupied" }),
    ).toBeVisible({ timeout: 5_000 });

    await right.setOffline(true);
    await expect(
      other.getByText(
        "No internet. Bills cannot be saved. Your current order is kept on this computer.",
      ),
    ).toBeVisible();
    await right.setOffline(false);
    await expect(
      other.getByText(
        "No internet. Bills cannot be saved. Your current order is kept on this computer.",
      ),
    ).toBeHidden();
    await expect(other.getByText("Reconnecting", { exact: true })).toBeHidden();
    await expect(
      other.getByRole("button", { name: "H2, Occupied" }),
    ).toBeVisible();

    await openMoreActions();
    await manager.getByRole("button", { name: "Delete" }).click();
    const voidDialog = manager
      .getByRole("dialog", { name: "Delete" })
      .filter({ visible: true });
    // The listed reason is enough: no PIN is asked.
    await expect(voidDialog.getByLabel(/PIN/)).toHaveCount(0);
    await voidDialog.getByRole("button", { name: "Delete" }).click();
    await expect(other.getByRole("button", { name: "H2, Free" })).toBeVisible({
      timeout: 5_000,
    });

    await left.close();
    await right.close();
  });
});
