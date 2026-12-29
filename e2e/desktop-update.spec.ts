import { expect, test, type Page } from "@playwright/test";

import { addRegisterItem, signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

/**
 * The Update available dialog (docs/desktop-updates.md). The desktop shell is
 * mocked in the page: `update_status` answers from `window.__updateMock` and
 * `update_install` reports progress, then fails like an interrupted download.
 * Nothing is installed.
 */
const local = e2eEnv();

type MockStatus = {
  enabled: boolean;
  available: boolean;
  version: string | null;
  currentVersion: string;
  notes: string | null;
  mandatory: boolean;
  requiredSchema: number | null;
  liveSchema: number | null;
  compatible: boolean;
  installing: boolean;
};

const available: MockStatus = {
  enabled: true,
  available: true,
  version: "9.9.9",
  currentVersion: "0.6.0",
  notes: "Faster bill printing.",
  mandatory: false,
  requiredSchema: 1,
  liveSchema: 1,
  compatible: true,
  installing: false,
};

async function mockShell(page: Page, status: MockStatus) {
  await page.addInitScript((mock: MockStatus) => {
    const callbacks = new Map<number, (message: unknown) => void>();
    let nextId = 1;
    const w = window as unknown as Record<string, unknown>;
    w.isTauri = true;
    w.__updateInstalls = 0;
    w.__TAURI_INTERNALS__ = {
      transformCallback(callback: (message: unknown) => void) {
        const id = nextId++;
        callbacks.set(id, callback);
        return id;
      },
      unregisterCallback(id: number) {
        callbacks.delete(id);
      },
      async invoke(cmd: string, args: Record<string, unknown>) {
        if (cmd === "update_status") {
          return mock;
        }
        if (cmd === "update_install") {
          w.__updateInstalls = Number(w.__updateInstalls) + 1;
          const channel = args.onProgress as {
            onmessage: (message: unknown) => void;
          };
          channel.onmessage({
            phase: "downloading",
            downloaded: 4 * 1024 * 1024,
            total: 40 * 1024 * 1024,
          });
          await new Promise((done) => setTimeout(done, 1_500));
          throw "The update could not be installed. The till keeps working on this version; try again later.";
        }
        throw new Error(`Command ${cmd} not allowed`);
      },
    };
  }, status);
}

function updateDialog(page: Page) {
  return page.getByRole("dialog", { name: "Update available" });
}

test.describe("desktop updates", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test.beforeEach(async ({ page }) => {
    // Each test starts without a "Later" from an earlier one.
    await page.addInitScript(() => {
      if (!sessionStorage.getItem("update-test-started")) {
        sessionStorage.setItem("update-test-started", "1");
        localStorage.removeItem("pos-update-later");
      }
    });
  });

  test("a browser without the desktop shell shows nothing", async ({
    page,
  }) => {
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.waitForTimeout(1_500);
    await expect(updateDialog(page)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Update now" })).toHaveCount(
      0,
    );
  });

  test("owner sees the update, can defer it, and sees progress and failures", async ({
    page,
  }) => {
    await mockShell(page, available);
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");

    const dialog = updateDialog(page);
    await expect(dialog).toBeVisible();
    await expect(dialog).toContainText("Version 9.9.9");
    await expect(dialog).toContainText("Faster bill printing.");

    // Update now: progress, then the failure in words; the app keeps working.
    await dialog.getByRole("button", { name: "Update now" }).click();
    await expect(dialog.getByRole("progressbar")).toBeVisible();
    await expect(dialog).toContainText("Downloading 4.0 of 40.0 MB");
    await expect(dialog).toContainText("The update did not install.");
    await expect(dialog).toContainText("keeps working on this version");
    expect(
      await page.evaluate(
        () =>
          (window as unknown as { __updateInstalls: number }).__updateInstalls,
      ),
    ).toBe(1);

    // Later: gone, and still gone after the app is opened again.
    await dialog.getByRole("button", { name: "Later" }).click();
    await expect(dialog).toBeHidden();
    await page.reload();
    await expect(
      page.getByRole("heading", { name: "Point of sale", level: 1 }),
    ).toBeVisible();
    await page.waitForTimeout(1_500);
    await expect(updateDialog(page)).toHaveCount(0);
  });

  test("Update now waits while the cart has items not billed yet", async ({
    page,
  }) => {
    await mockShell(page, { ...available, version: "9.9.8" });
    await signInStaff(page, "manager.harbour@example.test", "Point of sale");
    await updateDialog(page).getByRole("button", { name: "Later" }).click();

    await addRegisterItem(page, "lime");
    await page.evaluate(() => localStorage.removeItem("pos-update-later"));
    await page.reload();

    const dialog = updateDialog(page);
    await expect(dialog).toBeVisible();
    await expect(
      dialog.getByRole("button", { name: "Update now" }),
    ).toBeDisabled();
    await expect(dialog).toContainText(
      "your cart has items that are not billed yet",
    );
  });

  test("an update that needs a newer database is not offered", async ({
    page,
  }) => {
    await mockShell(page, {
      ...available,
      requiredSchema: 2,
      compatible: false,
    });
    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.waitForTimeout(1_500);
    await expect(updateDialog(page)).toHaveCount(0);
  });

  test("a cashier never gets an install button", async ({ page }) => {
    await mockShell(page, available);
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await page.waitForTimeout(1_500);
    await expect(updateDialog(page)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Update now" })).toHaveCount(
      0,
    );
    await expect(
      page.getByText("Ask your admin to update this till."),
    ).toHaveCount(0);
  });

  test("a cashier is asked to fetch an admin for a mandatory update", async ({
    page,
  }) => {
    await mockShell(page, { ...available, mandatory: true });
    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await expect(
      page.getByText("Update 9.9.9 is required on this till."),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Update now" })).toHaveCount(
      0,
    );
    await page.getByRole("button", { name: "Hide this message" }).click();
    await expect(
      page.getByText("Update 9.9.9 is required on this till."),
    ).toBeHidden();
  });
});
