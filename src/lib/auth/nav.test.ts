import { describe, expect, it } from "vitest";

import {
  allStaffRoles,
  canAccessPath,
  currentSidebarHref,
  destinationsForRole,
  homeForRole,
  linksForRole,
  ROUTE_ACCESS,
  sectionTabsForPath,
  sidebarItemsForRole,
  staffDestinations,
  type AppRoute,
  type StaffRole,
} from "@/lib/auth/nav";

const EXPECTED_SIDEBAR_BY_ROLE: Record<
  StaffRole,
  { label: string; href: string }[]
> = {
  owner: [
    { label: "POS", href: "/pos" },
    { label: "Tables", href: "/tables" },
    { label: "Menu", href: "/admin/menu" },
    { label: "Inventory", href: "/admin/inventory" },
    { label: "Customers", href: "/admin/customers" },
    { label: "Reports", href: "/admin/reports" },
    { label: "Team", href: "/admin/staff" },
    { label: "Settings", href: "/admin/restaurant" },
  ],
  manager: [
    { label: "POS", href: "/pos" },
    { label: "Tables", href: "/tables" },
    { label: "Menu", href: "/admin/menu" },
    { label: "Inventory", href: "/admin/inventory" },
    { label: "Customers", href: "/admin/customers" },
    { label: "Reports", href: "/admin/reports" },
    { label: "Team", href: "/attendance" },
  ],
  cashier: [
    { label: "POS", href: "/pos" },
    { label: "Tables", href: "/tables" },
    { label: "Inventory", href: "/admin/inventory" },
    { label: "Reports", href: "/admin/reports/bills" },
    { label: "Team", href: "/attendance" },
  ],
  captain: [
    { label: "Tables", href: "/tables" },
    { label: "Attendance", href: "/attendance" },
  ],
  kitchen: [{ label: "Attendance", href: "/attendance" }],
  inventory: [
    { label: "Inventory", href: "/admin/inventory" },
    { label: "Attendance", href: "/attendance" },
  ],
};

describe("ROUTE_ACCESS and nav consistency", () => {
  it("grants every staff role access to /attendance", () => {
    for (const role of allStaffRoles) {
      expect(ROUTE_ACCESS["/attendance"]).toContain(role);
      expect(canAccessPath(role, "/attendance")).toBe(true);
    }
  });

  for (const role of allStaffRoles) {
    it(`builds consistent sidebar, search links, and home route for ${role}`, () => {
      const sidebar = sidebarItemsForRole(role).map(({ label, href }) => ({
        label,
        href,
      }));
      expect(sidebar).toEqual(EXPECTED_SIDEBAR_BY_ROLE[role]);

      const home = homeForRole(role);
      expect(home).not.toBe("/forbidden");
      expect(canAccessPath(role, home)).toBe(true);

      for (const link of linksForRole(role)) {
        expect(canAccessPath(role, link.href)).toBe(true);
      }

      for (const destination of destinationsForRole(role)) {
        expect(canAccessPath(role, destination.href)).toBe(true);
      }

      const routes = Object.keys(ROUTE_ACCESS) as AppRoute[];
      const blocked = routes.filter((route) => !canAccessPath(role, route));
      const allLinkHrefs = new Set(
        linksForRole(role).map((item) => item.href.split("?")[0]),
      );
      for (const route of blocked) {
        expect(allLinkHrefs.has(route)).toBe(false);
      }
    });
  }

  it("shows Attendance in the kitchen sidebar nav", () => {
    expect(sidebarItemsForRole("kitchen")).toEqual([
      expect.objectContaining({ label: "Attendance", href: "/attendance" }),
    ]);
  });

  it("places Floor & Tables under the Tables section with its own floor-plan icon", () => {
    const floorDest = staffDestinations.find(
      (item) => item.href === "/admin/floors",
    );
    expect(floorDest?.icon).toBe("floors");

    for (const role of ["owner", "manager"] as const) {
      const sidebar = sidebarItemsForRole(role);
      // Settings is owner-only (see the test below).
      expect(sidebar.some((item) => item.label === "Settings")).toBe(
        role === "owner",
      );
      const tablesItem = sidebar.find((item) => item.label === "Tables");
      expect(tablesItem?.icon).toBe("tables");
      expect(tablesItem?.matchPrefixes).toContain("/admin/floors");

      // One row of tabs on Tables (Floor | Requests, in the page). The
      // sidebar moves between Tables and Floor & Tables.
      expect(sectionTabsForPath(role, "/tables", null)).toBeNull();
      expect(sectionTabsForPath(role, "/admin/floors", null)).toBeNull();
    }

    expect(sectionTabsForPath("cashier", "/tables", null)).toBeNull();
  });

  it("matches longest route prefix for nested routes", () => {
    expect(canAccessPath("cashier", "/admin/reports/bills")).toBe(true);
    expect(canAccessPath("cashier", "/admin/reports")).toBe(false);
    expect(canAccessPath("inventory", "/admin/purchasing/123")).toBe(true);
    expect(canAccessPath("cashier", "/admin/purchasing/123")).toBe(false);
  });

  it("marks exactly one sidebar item current, by the longest prefix", () => {
    const items = sidebarItemsForRole("owner");
    expect(currentSidebarHref(items, "/admin/dashboard")).toBe(
      items.find((item) => item.label === "Reports")?.href,
    );
    expect(currentSidebarHref(items, "/admin/floors")).toBe(
      items.find((item) => item.label === "Tables")?.href,
    );
    expect(currentSidebarHref(items, "/admin")).toBe(
      items.find((item) => item.label === "Tables")?.href,
    );
    expect(currentSidebarHref(items, "/pos")).toBe("/pos");
    expect(currentSidebarHref(items, "/nowhere")).toBeNull();
  });

  it("has no Captain screen; captains start on Tables", () => {
    for (const role of allStaffRoles) {
      expect(
        sidebarItemsForRole(role).some((item) => item.label === "Captain"),
      ).toBe(false);
      expect(canAccessPath(role, "/captain")).toBe(false);
    }
    expect(homeForRole("captain")).toBe("/tables");
  });

  it("has no Channels or Reconciliation screen for any role", () => {
    const removed = ["/admin/channels", "/admin/reconciliation"];
    for (const route of removed) {
      expect(Object.keys(ROUTE_ACCESS)).not.toContain(route);
      expect(staffDestinations.map((item) => item.href)).not.toContain(route);
    }
    for (const role of allStaffRoles) {
      const reportTabs = (
        sectionTabsForPath(role, "/admin/reports", null)?.options ?? []
      ).map((tab) => tab.label);
      expect(reportTabs).not.toContain("Channels");
      expect(reportTabs).not.toContain("Reconciliation");
      expect(linksForRole(role).map((link) => link.href)).not.toContain(
        "/admin/channels",
      );
    }
  });

  it("shows Settings in the sidebar for the owner only", () => {
    for (const role of allStaffRoles) {
      expect(
        sidebarItemsForRole(role).some((item) => item.label === "Settings"),
      ).toBe(role === "owner");
    }
  });
});
