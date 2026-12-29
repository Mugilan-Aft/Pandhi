import { randomUUID } from "node:crypto";

import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { expect, test, type BrowserContext } from "@playwright/test";

import {
  allStaffRoles,
  homeForRole,
  ROUTE_ACCESS,
  sidebarItemsForRole,
  type StaffRole,
} from "../src/lib/auth/nav";
import {
  addRegisterItem,
  checkoutDialog,
  signInStaff,
  testDb,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

const roleAccounts: Record<
  StaffRole,
  { email: string; landingHeading: string }
> = {
  owner: {
    email: "owner.harbour@example.test",
    landingHeading: "Point of sale",
  },
  manager: {
    email: "manager.harbour@example.test",
    landingHeading: "Point of sale",
  },
  cashier: {
    email: "cashier.harbour@example.test",
    landingHeading: "Point of sale",
  },
  captain: {
    email: "captain.harbour@example.test",
    landingHeading: "Tables",
  },
  kitchen: {
    email: "kitchen.harbour@example.test",
    landingHeading: "Attendance",
  },
  inventory: {
    email: "inventory.harbour@example.test",
    landingHeading: "Inventory",
  },
};

const routeRoles: Record<string, readonly StaffRole[]> = {
  ...ROUTE_ACCESS,
  "/admin/purchasing/11111111-1111-4111-8111-11111111f421":
    ROUTE_ACCESS["/admin/purchasing"],
};

type ActionPolicy = readonly StaffRole[] | "public";

const actionRoles: Record<string, ActionPolicy> = {
  // Auth
  "src/lib/auth/actions.ts::signIn": "public",
  "src/lib/auth/actions.ts::signOut": "public",
  "src/lib/auth/actions.ts::selectTerminal": allStaffRoles,
  "src/lib/auth/actions.ts::createStaff": ["owner"],
  "src/lib/auth/actions.ts::updateStaff": ["owner"],
  "src/lib/auth/actions.ts::resetStaffPassword": ["owner"],
  "src/lib/auth/actions.ts::deleteStaff": ["owner"],
  "src/lib/auth/owner-actions.ts::unlockOwnerArea": ["owner"],
  "src/lib/auth/owner-actions.ts::keepOwnerAreaOpen": ["owner"],

  // Attendance
  "src/lib/attendance/actions.ts::loadAttendance": allStaffRoles,
  "src/lib/attendance/actions.ts::clockIn": allStaffRoles,
  "src/lib/attendance/actions.ts::clockOut": allStaffRoles,
  "src/lib/attendance/actions.ts::correctAttendance": ["owner", "manager"],
  "src/lib/attendance/actions.ts::exportAttendanceMonth": ["owner", "manager"],
  "src/lib/attendance/actions.ts::saveAttendanceSettings": ["owner", "manager"],

  // Billing
  "src/lib/billing/actions.ts::previewBill": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/billing/actions.ts::placeOrder": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/billing/actions.ts::addItems": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/billing/actions.ts::settleBill": ["owner", "manager", "cashier"],
  "src/lib/billing/actions.ts::voidBill": ["owner", "manager"],
  "src/lib/billing/actions.ts::returnBill": ["owner", "manager", "cashier"],
  "src/lib/billing/actions.ts::reissueBill": ["owner", "manager", "cashier"],
  "src/lib/billing/actions.ts::requestBillAction": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/billing/actions.ts::approveBillAction": ["owner", "manager"],

  // Customer QR (public) & staff handlers
  "src/lib/customer/actions.ts::loadCustomerMenu": "public",
  "src/lib/customer/actions.ts::placeCustomerOrder": "public",
  "src/lib/customer/actions.ts::customerOrderStatus": "public",
  "src/lib/customer/actions.ts::customerServiceRequest": "public",
  "src/lib/customer/actions.ts::customerFeedback": "public",
  "src/lib/customer/staff-actions.ts::acceptCustomerOrder": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/customer/staff-actions.ts::completeServiceRequest": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/customer/staff-actions.ts::acknowledgeServiceRequest": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],

  // Customers & loyalty
  "src/lib/customers/actions.ts::loadCustomers": ["owner", "manager"],
  "src/lib/customers/actions.ts::loadPointsHistory": ["owner", "manager"],
  "src/lib/customers/actions.ts::saveCustomerProfile": ["owner", "manager"],
  "src/lib/customers/actions.ts::saveLoyaltyProgram": ["owner", "manager"],
  "src/lib/customers/actions.ts::saveMembershipTier": ["owner", "manager"],
  "src/lib/customers/actions.ts::enrolCustomer": ["owner", "manager"],
  "src/lib/customers/actions.ts::adjustLoyaltyPoints": ["owner", "manager"],
  "src/lib/customers/actions.ts::exportCustomer": ["owner"],
  "src/lib/customers/actions.ts::deleteCustomerData": ["owner"],
  "src/lib/customers/actions.ts::mergeCustomers": ["owner", "manager"],
  "src/lib/customers/actions.ts::deleteMistakenCustomer": ["owner", "manager"],
  "src/lib/customers/actions.ts::sendCustomerCode": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/customers/actions.ts::confirmCustomerCode": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],

  // Expenses
  "src/lib/expenses/actions.ts::loadExpenses": ["owner", "manager", "cashier"],
  "src/lib/expenses/actions.ts::saveExpense": ["owner", "manager", "cashier"],
  "src/lib/expenses/actions.ts::uploadExpenseAttachment": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/expenses/actions.ts::saveExpensePolicy": ["owner", "manager"],
  "src/lib/expenses/actions.ts::saveExpenseCategory": ["owner", "manager"],
  "src/lib/expenses/actions.ts::decideExpense": ["owner", "manager"],

  // Floor
  "src/lib/floor/actions.ts::openTable": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::moveTable": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::mergeTables": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::splitBill": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::transferItems": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::reserveTable": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::updateReservation": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::markReservationNoShow": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::releaseTable": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::cancelEmptyBill": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::clearBillRequest": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::setReservationGraceMinutes": ["owner", "manager"],
  "src/lib/floor/actions.ts::rotateTableQr": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/floor/actions.ts::requestTableBill": "public",
  "src/lib/floor/admin-actions.ts::saveFloor": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::reorderFloors": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::deleteFloor": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::saveTable": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::createTablesBulk": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::setTableActive": ["owner", "manager"],
  "src/lib/floor/admin-actions.ts::deleteTable": ["owner", "manager"],

  // Inventory
  "src/lib/inventory/actions.ts::loadInventory": [
    "owner",
    "manager",
    "inventory",
    "cashier",
  ],
  "src/lib/inventory/actions.ts::uploadWastagePhoto": [
    "owner",
    "manager",
    "inventory",
    "cashier",
  ],
  "src/lib/inventory/actions.ts::recordWastage": [
    "owner",
    "manager",
    "inventory",
    "cashier",
  ],
  "src/lib/inventory/actions.ts::receiveStock": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/inventory/actions.ts::adjustStock": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/inventory/actions.ts::countStock": ["owner", "manager", "inventory"],
  "src/lib/inventory/actions.ts::countStockBatch": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/inventory/actions.ts::produceStock": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/inventory/actions.ts::approveWastage": ["owner", "manager"],

  // Kitchen
  "src/lib/kitchen/actions.ts::listKots": [
    "owner",
    "manager",
    "cashier",
    "captain",
    "kitchen",
  ],

  "src/lib/kitchen/actions.ts::listUnprintedQrKots": [
    "owner",
    "manager",
    "cashier",
    "captain",
    "kitchen",
  ],
  "src/lib/kitchen/actions.ts::listKitchenTickets": [
    "owner",
    "manager",
    "cashier",
    "captain",
    "kitchen",
  ],
  "src/lib/kitchen/actions.ts::markKotPrinted": [
    "owner",
    "manager",
    "cashier",
    "captain",
    "kitchen",
  ],
  "src/lib/menu/actions.ts::removeMenuImage": ["owner", "manager"],
  "src/lib/menu/actions.ts::checkGuestPhotos": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveDish": ["owner", "manager"],
  "src/lib/menu/actions.ts::setRoomPricesFromBase": ["owner", "manager"],
  "src/lib/pos/printer-actions.ts::saveKitchenPrinter": ["owner"],
  "src/lib/pos/printer-actions.ts::saveBillPrinter": ["owner"],
  "src/lib/pos/printer-actions.ts::loadBillPrinterSettings": ["owner"],
  "src/lib/restaurant/actions.ts::savePrinterSettings": ["owner"],
  "src/lib/restaurant/actions.ts::removeRestaurantLogo": ["owner"],
  "src/lib/restaurant/actions.ts::uploadRestaurantLogo": ["owner"],
  "src/lib/pos/actions.ts::attachOpenBillCustomer": [
    "owner",
    "manager",
    "cashier",
  ],

  // Menu
  "src/lib/menu/actions.ts::saveStation": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveCategory": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveMenuItem": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveVariant": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveAddonGroup": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveAddon": ["owner", "manager"],
  "src/lib/menu/actions.ts::setOrderPrice": ["owner", "manager"],
  "src/lib/menu/actions.ts::quoteItem": ["owner", "manager"],
  "src/lib/menu/actions.ts::saveDiscount": ["owner", "manager"],
  "src/lib/menu/actions.ts::previewMenuCsv": ["owner", "manager"],
  "src/lib/menu/actions.ts::importMenuCsv": ["owner", "manager"],
  "src/lib/menu/actions.ts::exportMenuCsv": ["owner", "manager"],
  "src/lib/menu/actions.ts::uploadMenuImage": ["owner", "manager"],

  // Notifications
  "src/lib/notifications/actions.ts::markNotificationRead": [
    "owner",
    "manager",
    "cashier",
  ],

  // Payments
  "src/lib/restaurant/actions.ts::saveRestaurantProfile": ["owner"],
  "src/lib/restaurant/actions.ts::saveKitchenSettings": ["owner"],
  "src/lib/restaurant/revision-actions.ts::saveRevisionSettings": ["owner"],
  "src/lib/payments/actions.ts::confirmUpiPayment": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/payments/actions.ts::refundPayment": ["owner", "manager"],
  "src/lib/payments/actions.ts::startCustomerPayment": "public",
  "src/lib/payments/actions.ts::finishCustomerPayment": "public",

  // POS
  "src/lib/pos/actions.ts::placeRegister": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::requestDiscount": ["cashier"],
  "src/lib/pos/bill-edit-actions.ts::loadBillForEdit": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/pos/bill-edit-actions.ts::reviseOpenBill": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/pos/actions.ts::decideDiscount": ["owner", "manager"],
  "src/lib/pos/actions.ts::paymentRemainder": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::tenderResult": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::findCustomer": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::searchCustomers": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::createCustomer": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::holdOrder": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::listHeld": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::recallHeld": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],
  "src/lib/pos/actions.ts::loadPrintState": ["owner", "manager", "cashier"],
  "src/lib/pos/actions.ts::recordBillPrint": ["owner", "manager", "cashier"],
  "src/lib/pos/actions.ts::loadReceipt": [
    "owner",
    "manager",
    "cashier",
    "captain",
  ],

  // Purchasing
  "src/lib/purchasing/actions.ts::loadPurchasing": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::loadPurchaseOrder": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::saveVendor": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::savePurchaseOrder": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::sendPurchaseOrder": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::closePurchaseOrder": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::postGoodsReceipt": [
    "owner",
    "manager",
    "inventory",
  ],
  "src/lib/purchasing/actions.ts::returnPurchase": [
    "owner",
    "manager",
    "inventory",
  ],

  // Reports
  "src/lib/reports/actions.ts::loadExceptions": ["owner", "manager"],
  "src/lib/reports/revision-actions.ts::loadRevisedBills": ["owner", "manager"],
  "src/lib/reports/revision-actions.ts::loadBillRevisions": [
    "owner",
    "manager",
    "cashier",
  ],
  "src/lib/reports/actions.ts::loadReportDirectory": ["owner", "manager"],
  "src/lib/reports/actions.ts::loadReport": ["owner", "manager"],
  "src/lib/reports/actions.ts::exportReportCsv": ["owner", "manager"],
  "src/lib/reports/actions.ts::exportReportXlsx": ["owner", "manager"],
  "src/lib/reports/actions.ts::exportGstCsv": ["owner", "manager"],
  "src/lib/reports/actions.ts::loadBulkBills": ["owner", "manager", "cashier"],
  "src/lib/reports/actions.ts::loadDashboardBoard": ["owner", "manager"],
  "src/lib/reports/actions.ts::solveComplaint": ["owner", "manager"],

  // Shifts
  "src/lib/shifts/actions.ts::loadShiftDesk": ["owner", "manager", "cashier"],
  "src/lib/shifts/actions.ts::openShift": ["owner", "manager", "cashier"],
  "src/lib/shifts/actions.ts::recordCashDrop": ["owner", "manager", "cashier"],
  "src/lib/shifts/actions.ts::closeShift": ["owner", "manager", "cashier"],
  "src/lib/shifts/actions.ts::saveShiftChecklists": ["owner"],

  // Integrations
  "src/integrations/messaging/actions.ts::sendBillOnWhatsApp": [
    "owner",
    "manager",
    "cashier",
  ],
};

type ManifestAction = {
  id: string;
  key: string;
  route: string;
};

function workerToUrlPath(workerKey: string): string {
  const withoutPage = workerKey.replace(/\/page$/, "");
  const segments = withoutPage
    .split("/")
    .filter(
      (seg) => seg !== "app" && !(seg.startsWith("(") && seg.endsWith(")")),
    );
  const joined = "/" + segments.join("/");
  return joined
    .replace("[token]", "harbour-table-1")
    .replace("[id]", "11111111-1111-4111-8111-11111111f421");
}

function loadCompiledActions(): ManifestAction[] {
  const distDir = process.env.NEXT_DIST_DIR || ".next";
  const manifestPath = resolve(
    process.cwd(),
    distDir,
    "server",
    "server-reference-manifest.json",
  );
  const raw = JSON.parse(readFileSync(manifestPath, "utf8")) as {
    node?: Record<
      string,
      {
        filename: string;
        exportedName: string;
        workers: Record<string, unknown>;
      }
    >;
  };
  // Actions that only a route handler imports cannot be posted to a page.
  const entries = Object.entries(raw.node ?? {}).filter(([, entry]) =>
    Object.keys(entry.workers).some((worker) => worker.endsWith("/page")),
  );
  return entries.map(([id, entry]) => {
    const normalizedFile = entry.filename.replaceAll("\\", "/");
    const worker =
      Object.keys(entry.workers).find((key) => key.endsWith("/page")) ??
      "app/(staff)/attendance/page";
    return {
      id,
      key: `${normalizedFile}::${entry.exportedName}`,
      route: workerToUrlPath(worker),
    };
  });
}

test.describe("role matrix across every route and Server Action", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("enforces role access on every staff route and Server Action", async ({
    browser,
  }) => {
    test.setTimeout(240_000);
    const compiled = loadCompiledActions();
    const unmapped = compiled
      .map((action) => action.key)
      .filter((key) => !(key in actionRoles));
    expect(unmapped).toEqual([]);

    const contexts = new Map<StaffRole | "anon", BrowserContext>();
    contexts.set("anon", await browser.newContext());

    for (const role of allStaffRoles) {
      const ctx = await browser.newContext();
      const page = await ctx.newPage();
      await signInStaff(
        page,
        roleAccounts[role].email,
        roleAccounts[role].landingHeading,
      );
      await page.close();
      contexts.set(role, ctx);
    }

    try {
      // 1. Unauthenticated must redirect to /login for every staff route and staff Server Action.
      const anon = contexts.get("anon")!;
      for (const route of Object.keys(routeRoles)) {
        const res = await anon.request.get(route, { maxRedirects: 0 });
        expect(
          res.status(),
          `unauthenticated GET ${route} should redirect`,
        ).toBeGreaterThanOrEqual(300);
        expect(
          res.status(),
          `unauthenticated GET ${route} should redirect`,
        ).toBeLessThan(400);
        expect(res.headers().location).toContain("/login");
      }

      for (const action of compiled) {
        const policy = actionRoles[action.key];
        if (policy === "public") {
          continue;
        }
        const res = await anon.request.post(action.route, {
          headers: {
            "Next-Action": action.id,
            Accept: "text/x-component",
            "Content-Type": "text/plain;charset=UTF-8",
          },
          data: "[null]",
          maxRedirects: 0,
        });
        const redirectHeader =
          res.headers()["x-action-redirect"] ?? res.headers().location ?? "";
        expect(
          res.status() === 403 || redirectHeader.includes("/login"),
          `unauthenticated POST ${action.key} got status=${res.status()} redirect=${redirectHeader}`,
        ).toBe(true);
      }

      // 2. Every authenticated staff role across every staff Server Action.
      for (const role of allStaffRoles) {
        const ctx = contexts.get(role)!;

        // Test every staff Server Action in batches for speed.
        const staffActions = compiled.filter(
          (action) =>
            actionRoles[action.key] !== "public" &&
            action.key !== "src/lib/auth/actions.ts::signOut",
        );

        for (let i = 0; i < staffActions.length; i += 10) {
          const batch = staffActions.slice(i, i + 10);
          await Promise.all(
            batch.map(async (action) => {
              const allowed = actionRoles[action.key] as readonly StaffRole[];
              const res = await ctx.request.post(action.route, {
                headers: {
                  "Next-Action": action.id,
                  Accept: "text/x-component",
                  "Content-Type": "text/plain;charset=UTF-8",
                },
                data: "[null]",
                maxRedirects: 0,
              });
              const redirectHeader =
                res.headers()["x-action-redirect"] ??
                res.headers().location ??
                "";
              if (allowed.includes(role)) {
                expect(
                  res.status(),
                  `${role} POST ${action.key} should pass requireStaff (got ${res.status()})`,
                ).not.toBe(403);
                expect(
                  redirectHeader,
                  `${role} POST ${action.key} should not redirect to /login`,
                ).not.toContain("/login");
              } else {
                expect(
                  res.status(),
                  `${role} POST ${action.key} should be 403 forbidden`,
                ).toBe(403);
              }
            }),
          );
        }
      }
    } finally {
      await Promise.all([...contexts.values()].map((ctx) => ctx.close()));
    }
  });

  for (const role of allStaffRoles) {
    test(`${role}: nav links match ROUTE_ACCESS, allowed routes return 200, blocked routes render Not allowed`, async ({
      page,
    }) => {
      test.setTimeout(120_000);
      await signInStaff(
        page,
        roleAccounts[role].email,
        roleAccounts[role].landingHeading,
      );

      const expectedNav = sidebarItemsForRole(role);
      const navLinks = page.locator(
        'nav[aria-label="Staff"] a.staff-rail-link',
      );
      await expect(navLinks).toHaveCount(expectedNav.length);
      for (let i = 0; i < expectedNav.length; i += 1) {
        const item = expectedNav[i]!;
        await expect(navLinks.nth(i)).toHaveAttribute("href", item.href);
        await expect(navLinks.nth(i)).toContainText(item.label);
      }

      if (role === "kitchen") {
        await expect(
          page.getByRole("link", { name: "Attendance" }),
        ).toBeVisible();
      }

      for (const [route, allowed] of Object.entries(routeRoles)) {
        const response = await page.goto(route, {
          waitUntil: "load",
        });
        await expect(page.locator("h1").first()).toBeVisible();
        if (allowed.includes(role)) {
          expect(
            response?.status(),
            `${role} GET ${route} should return 200`,
          ).toBe(200);
          await expect(
            page.getByText("You do not have access to this page."),
          ).toHaveCount(0);
        } else {
          await expect(
            page.getByText("You do not have access to this page."),
          ).toBeVisible();
          await expect(
            page.getByRole("link", { name: "Go to my home page" }),
          ).toHaveAttribute("href", homeForRole(role));
        }
      }
    });
  }
});

test.describe("team people management", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("owner can create, edit and deactivate a staff member", async ({
    page,
  }) => {
    await signInStaff(
      page,
      roleAccounts.owner.email,
      roleAccounts.owner.landingHeading,
    );
    await page.goto("/admin/staff");
    await expect(
      page.getByRole("button", { name: "Add person" }),
    ).toBeVisible();

    // Last active owner cannot be deactivated
    await expect(
      page.getByRole("button", { name: /Deactivate .*Owner/i }),
    ).toBeDisabled();

    // 1. Create a non-cashier staff member (name, email, password and role)
    const suffix = Date.now().toString().slice(-4);
    const email = `e2e.team.${suffix}@example.test`;
    const addDrawer = page.getByRole("dialog", { name: "Add person" });
    await expect(async () => {
      if (!(await addDrawer.isVisible())) {
        await page.getByRole("button", { name: "Add person" }).click();
      }
      await expect(addDrawer).toBeVisible({ timeout: 2_000 });
    }).toPass({ timeout: 15_000 });
    await addDrawer.getByLabel("Name").fill("Kiran Verma");
    await addDrawer.getByLabel("Email").fill(email);
    await addDrawer.getByRole("combobox", { name: "Role" }).click();
    // Captain and Kitchen have no screen any more: nobody new gets them.
    await expect(
      page.getByRole("option", { name: /^(Kitchen|Captain)/ }),
    ).toHaveCount(0);
    await page.getByRole("option", { name: /Manager/i }).click();
    await expect(
      addDrawer.getByText(/Runs shifts, menu, inventory/i).first(),
    ).toBeVisible();
    await addDrawer.getByLabel("Temp password").fill(`Tmp-${randomUUID()}`);
    await expect(addDrawer.getByLabel("PIN")).toHaveCount(0);
    await addDrawer.getByRole("button", { name: "Create account" }).click();

    await expect(
      page.getByText("Kiran Verma").filter({ visible: true }).first(),
    ).toBeVisible();
    await expect(
      page.getByText(email).filter({ visible: true }).first(),
    ).toBeVisible();

    // 2. Edit name and role
    const editDrawer = page.getByRole("dialog", { name: /Edit / });
    await page
      .getByRole("button", { name: "Edit Kiran Verma" })
      .filter({ visible: true })
      .first()
      .click();
    await expect(editDrawer).toBeVisible();
    await editDrawer.getByLabel("Name").fill("Kiran Rao");
    await editDrawer.getByRole("combobox", { name: "Role" }).click();
    await page.getByRole("option", { name: /^Inventory/ }).click();
    await editDrawer.getByRole("button", { name: "Save changes" }).click();

    await expect(
      page.getByText("Kiran Rao").filter({ visible: true }).first(),
    ).toBeVisible();

    // 3. Soft deactivate and verify status changes to Inactive
    await page
      .getByRole("button", { name: "Deactivate Kiran Rao" })
      .filter({ visible: true })
      .first()
      .click();
    await expect(
      page
        .getByRole("button", { name: "Reactivate Kiran Rao" })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();

    // 4. Nothing here asks for a PIN.
    await expect(page.getByText(/\bPIN\b/)).toHaveCount(0);
  });

  test("owner sees why an email is refused, and can delete people", async ({
    page,
  }) => {
    const suffix = Date.now().toString().slice(-6);
    const email = `e2e.gone.${suffix}@example.test`;
    const name = `Meera ${suffix}`;
    const db = testDb();

    async function add() {
      await page.getByRole("button", { name: "Add person" }).click();
      const drawer = page.getByRole("dialog", { name: "Add person" });
      await drawer.getByLabel("Name").fill(name);
      await drawer.getByLabel("Email").fill(`  ${email.toUpperCase()} `);
      await drawer.getByLabel("Temp password").fill(`Tmp-${randomUUID()}`);
      await drawer.getByRole("button", { name: "Create account" }).click();
      return drawer;
    }
    async function remove() {
      await page
        .getByRole("button", { name: `Delete ${name}` })
        .filter({ visible: true })
        .first()
        .click();
      const dialog = page.getByRole("dialog", { name: `Delete ${name}?` });
      const confirm = dialog.getByRole("button", { name: "Delete person" });
      await expect(confirm).toBeDisabled();
      await dialog.getByLabel(/^Type /).fill(name);
      await confirm.click();
    }

    await signInStaff(
      page,
      roleAccounts.owner.email,
      roleAccounts.owner.landingHeading,
    );
    await page.goto("/admin/staff");
    await expect(
      page.getByRole("button", { name: /^Delete .*Owner/i }).first(),
    ).toBeDisabled();

    await add();
    await expect(page.getByText(`${name} added.`)).toBeVisible();

    const refused = await add();
    await expect(
      refused.getByText(/That email already has a login/),
    ).toBeVisible();
    await page.keyboard.press("Escape");

    // No records: removed, and the email can be used again.
    await remove();
    await expect(
      page.getByText(`${name} deleted.`, { exact: true }),
    ).toBeVisible();
    await add();
    await expect(page.getByText(`${name} added.`)).toBeVisible();

    // With an attendance record: archived, and the row stays.
    const { data: person } = await db
      .from("staff")
      .select("id, user_id, restaurant_id")
      .eq("display_name", name)
      .single();
    expect(person).not.toBeNull();
    const clocked = await db.from("attendance_entries").insert({
      user_id: person!.user_id,
      restaurant_id: person!.restaurant_id,
      business_date: new Date().toISOString().slice(0, 10),
      method: "tap",
    });
    expect(clocked.error).toBeNull();
    await remove();
    await expect(
      page.getByText(`${name} deleted. Their name stays on past records.`, {
        exact: true,
      }),
    ).toBeVisible();
    const { data: kept } = await db
      .from("staff")
      .select("active, archived_at")
      .eq("id", person!.id)
      .single();
    expect(kept?.active).toBe(false);
    expect(kept?.archived_at).not.toBeNull();

    // Their old email is free again.
    await add();
    await expect(page.getByText(`${name} added.`)).toBeVisible();
    await remove();

    await page.goto("/admin/audit");
    await expect(
      page
        .getByText(`Team member deleted: ${name} (records kept)`)
        .filter({ visible: true })
        .first(),
    ).toBeVisible();
  });
});

test.describe("floor and table management", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("manager can create, rename, move, and deactivate tables and hide inactive from POS", async ({
    page,
  }) => {
    await signInStaff(
      page,
      roleAccounts.manager.email,
      roleAccounts.manager.landingHeading,
    );
    await page.goto("/tables");
    await page.getByRole("link", { name: "Manage tables" }).click();
    await expect(
      page.getByRole("heading", { name: "Floor & Tables", level: 1 }),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Add floor" })).toBeVisible();

    const suffix = Date.now().toString().slice(-4);
    const floorA = `Rooftop ${suffix}`;
    const floorB = `Patio ${suffix}`;
    const tableInitial = `R-${suffix}`;
    const tableRenamed = `R-VIP-${suffix}`;

    // 1. Create two floors
    await expect(async () => {
      if (!(await page.getByLabel("Floor name").isVisible())) {
        await page.getByRole("button", { name: "Add floor" }).click();
      }
      await expect(page.getByLabel("Floor name")).toBeVisible({
        timeout: 2_000,
      });
    }).toPass({ timeout: 15_000 });
    await page.getByLabel("Floor name").fill(floorA);
    await page.getByRole("button", { name: "Save floor" }).click();
    await expect(page.getByText(`Added floor ${floorA}.`)).toBeVisible();

    await page.getByRole("button", { name: "Add floor" }).click();
    await page.getByLabel("Floor name").fill(floorB);
    await page.getByRole("button", { name: "Save floor" }).click();
    await expect(page.getByText(`Added floor ${floorB}.`)).toBeVisible();

    // Switch to floorA and create a table
    await page.getByRole("button", { name: floorA, exact: true }).click();
    await page.getByRole("button", { name: "Add table", exact: true }).click();
    const tableDialog = page
      .getByRole("dialog")
      .filter({ has: page.getByLabel("Table name") })
      .filter({ visible: true })
      .first();
    await tableDialog.getByLabel("Table name").fill(tableInitial);
    await tableDialog.getByLabel("Seats").fill("4");
    await tableDialog.getByRole("button", { name: "Save table" }).click();
    await expect(
      page
        .getByText(tableInitial, { exact: true })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();

    // Cannot delete floorA while it has a table
    await expect(
      page.getByRole("button", { name: `Delete ${floorA}` }),
    ).toBeDisabled();

    // 2. Rename table, update seats, and move to floorB
    await page
      .getByRole("button", { name: `Edit ${tableInitial}` })
      .filter({ visible: true })
      .first()
      .click();
    await tableDialog.getByRole("combobox", { name: "Floor" }).click();
    await page.getByRole("option", { name: floorB }).click();
    await tableDialog.getByLabel("Table name").fill(tableRenamed);
    await tableDialog.getByLabel("Seats").fill("6");
    await tableDialog.getByRole("button", { name: "Save table" }).click();

    await expect(
      page
        .getByText(tableRenamed, { exact: true })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();
    await expect(
      page.getByText(/1 table · 1 active · 0 in use/).first(),
    ).toBeVisible();
    await expect(
      page.getByRole("button", { name: `Delete table ${tableRenamed}` }),
    ).toBeVisible();
    await expect(
      page.getByRole("button", { name: "Delete table H1" }),
    ).toHaveCount(0);
    await expect(
      page.getByText("6 seats").filter({ visible: true }).first(),
    ).toBeVisible();

    // Now empty floorA can be deleted
    await expect(
      page.getByRole("button", { name: `Delete ${floorA}` }),
    ).toBeEnabled();
    await page.getByRole("button", { name: `Delete ${floorA}` }).click();
    await expect(page.getByText(`Deleted floor ${floorA}.`)).toBeVisible();

    // 3. Deactivate table (soft deactivation, hidden by default, shown via Show inactive)
    await page
      .getByRole("button", { name: `Deactivate ${tableRenamed}` })
      .filter({ visible: true })
      .first()
      .click();
    await expect(page.getByText(`Deactivated ${tableRenamed}.`)).toBeVisible();
    await expect(
      page.getByText(tableRenamed, { exact: true }).filter({ visible: true }),
    ).toHaveCount(0);

    await page.getByRole("switch", { name: "Show inactive" }).click();
    await expect(
      page
        .getByText(tableRenamed, { exact: true })
        .filter({ visible: true })
        .first(),
    ).toBeVisible();

    // 4. Verify deactivated table is hidden from POS table picker
    await page.goto("/pos");
    await addRegisterItem(page, "lime");
    await page.keyboard.press("Enter");
    const checkout = checkoutDialog(page);
    await checkout.getByRole("button", { name: "AC", exact: true }).click();
    await expect(
      checkout.getByRole("radio", { name: new RegExp(tableRenamed) }),
    ).toHaveCount(0);
  });
});
