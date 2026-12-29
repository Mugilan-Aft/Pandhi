import type { AppIconName } from "@/components/icons/app-icon";
import type { Database } from "@/lib/db/database.types";

export type StaffRole = Database["public"]["Enums"]["staff_role"];

export const allStaffRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
  "kitchen",
  "inventory",
] as const satisfies readonly StaffRole[];

export const ROUTE_ACCESS = {
  "/pos": ["owner", "manager", "cashier"],
  "/tables": ["owner", "manager", "cashier", "captain"],
  "/shifts": ["owner", "manager", "cashier"],
  "/attendance": [
    "owner",
    "manager",
    "cashier",
    "captain",
    "kitchen",
    "inventory",
  ],
  "/admin": ["owner", "manager"],
  "/admin/floors": ["owner", "manager"],
  "/admin/staff": ["owner"],
  "/admin/menu": ["owner", "manager"],
  "/admin/inventory": ["owner", "manager", "inventory", "cashier"],
  "/admin/purchasing": ["owner", "manager", "inventory"],
  "/admin/customers": ["owner", "manager"],
  "/admin/reports": ["owner", "manager"],
  "/admin/reports/bills": ["owner", "manager", "cashier"],
  "/admin/dashboard": ["owner", "manager"],
  "/admin/expenses": ["owner", "manager", "cashier"],
  "/admin/restaurant": ["owner"],
  "/admin/audit": ["owner", "manager"],
} as const satisfies Record<string, readonly StaffRole[]>;

export type AppRoute = keyof typeof ROUTE_ACCESS;

const ROUTE_PREFIXES_BY_LENGTH = (Object.keys(ROUTE_ACCESS) as AppRoute[]).sort(
  (left, right) => right.length - left.length,
);

export function stripQuery(href: string): string {
  return href.split("?")[0] ?? href;
}

export function matchRoutePrefix(pathname: string): AppRoute | null {
  const clean = stripQuery(pathname);
  for (const route of ROUTE_PREFIXES_BY_LENGTH) {
    if (clean === route || clean.startsWith(`${route}/`)) {
      return route;
    }
  }
  return null;
}

export function allowedRolesForPath(
  pathname: string,
): readonly StaffRole[] | null {
  const matched = matchRoutePrefix(pathname);
  return matched ? ROUTE_ACCESS[matched] : null;
}

export function canAccessRoute(role: StaffRole, route: AppRoute): boolean {
  return (ROUTE_ACCESS[route] as readonly StaffRole[]).includes(role);
}

export function canAccessPath(role: StaffRole, pathname: string): boolean {
  const allowed = allowedRolesForPath(pathname);
  return allowed ? allowed.includes(role) : false;
}

const HOME_PRIORITY: readonly AppRoute[] = [
  "/pos",
  // Captain accounts remain in the database; they work from Tables.
  "/tables",
  "/admin/inventory",
  "/attendance",
  "/shifts",
  "/admin/floors",
];

export function homeForRole(role: StaffRole): AppRoute | "/forbidden" {
  const first = HOME_PRIORITY.find((route) => canAccessRoute(role, route));
  return first ?? "/forbidden";
}

export type StaffDestination = {
  href: AppRoute;
  label: string;
  icon: AppIconName;
};

export const staffDestinations: readonly StaffDestination[] = [
  { href: "/pos", label: "POS", icon: "pos" },
  { href: "/tables", label: "Tables", icon: "tables" },
  { href: "/admin/floors", label: "Floor & Tables", icon: "floors" },
  { href: "/admin/dashboard", label: "Dashboard", icon: "dashboard" },
  { href: "/admin/reports", label: "Reports", icon: "reports" },
  { href: "/admin/reports/bills", label: "Bills", icon: "bills" },
  { href: "/admin/menu", label: "Menu", icon: "menu" },
  { href: "/admin/customers", label: "Customers", icon: "customers" },
  { href: "/admin/inventory", label: "Inventory", icon: "inventory" },
  { href: "/admin/purchasing", label: "Purchasing", icon: "purchasing" },
  { href: "/shifts", label: "Shifts", icon: "shifts" },
  { href: "/admin/expenses", label: "Expenses", icon: "expenses" },
  { href: "/admin/audit", label: "Audit log", icon: "audit" },
  { href: "/admin/staff", label: "People", icon: "team" },
  { href: "/admin/restaurant", label: "Settings", icon: "settings" },
  { href: "/attendance", label: "Attendance", icon: "attendance" },
];

export function destinationsForRole(
  role: StaffRole,
): readonly StaffDestination[] {
  return staffDestinations.filter((destination) =>
    canAccessRoute(role, destination.href),
  );
}

export type NavTab = {
  href: string;
  label: string;
};

const inventoryTabDefs: readonly NavTab[] = [
  { href: "/admin/inventory", label: "Stock" },
  { href: "/admin/purchasing", label: "Purchasing" },
  { href: "/admin/inventory?tab=count", label: "Count" },
  { href: "/admin/inventory?tab=wastage", label: "Wastage" },
];

const reportTabDefs: readonly NavTab[] = [
  { href: "/admin/reports", label: "Sales" },
  { href: "/admin/dashboard", label: "Dashboard" },
  { href: "/admin/reports/bills", label: "Bills" },
  { href: "/admin/expenses", label: "Expenses" },
  { href: "/admin/audit", label: "Audit log" },
];

const teamTabDefs: readonly NavTab[] = [
  { href: "/admin/staff", label: "People" },
  { href: "/attendance", label: "Attendance" },
  { href: "/shifts", label: "Shifts" },
];

const tablesTabDefs: readonly NavTab[] = [
  { href: "/tables", label: "Tables" },
  { href: "/admin/floors", label: "Floor & Tables" },
];

function allowedTabs(role: StaffRole, tabs: readonly NavTab[]): NavTab[] {
  return tabs.filter((tab) => canAccessPath(role, tab.href));
}

export function pathMatchesNav(pathname: string, href: string): boolean {
  const path = stripQuery(href);
  return pathname === path || pathname.startsWith(`${path}/`);
}

/**
 * The one sidebar item that owns `pathname`: the item whose matching prefix
 * is longest. A broad prefix such as `/admin` only wins when nothing more
 * specific matches.
 */
export function currentSidebarHref(
  items: readonly { href: string; matchPrefixes: readonly string[] }[],
  pathname: string,
): string | null {
  let best: { href: string; length: number } | null = null;
  for (const item of items) {
    for (const prefix of item.matchPrefixes) {
      if (
        pathMatchesNav(pathname, prefix) &&
        (!best || prefix.length > best.length)
      ) {
        best = { href: item.href, length: prefix.length };
      }
    }
  }
  return best?.href ?? null;
}

function longestMatchTab(pathname: string, links: readonly NavTab[]): string {
  return (
    links
      .filter((item) => pathMatchesNav(pathname, item.href))
      .sort((left, right) => right.href.length - left.href.length)[0]?.href ??
    links[0]?.href ??
    pathname
  );
}

export type SidebarNavItem = {
  href: string;
  label: string;
  icon: AppIconName;
  matchPrefixes: readonly string[];
};

export function sidebarItemsForRole(role: StaffRole): SidebarNavItem[] {
  const items: SidebarNavItem[] = [];

  if (canAccessRoute(role, "/pos")) {
    items.push({
      href: "/pos",
      label: "POS",
      icon: "pos",
      matchPrefixes: ["/pos"],
    });
  }

  const tableTabs = allowedTabs(role, tablesTabDefs);
  if (tableTabs.length > 0 && tableTabs[0]) {
    items.push({
      href: tableTabs[0].href,
      label: "Tables",
      icon: "tables",
      matchPrefixes: [
        ...tableTabs.map((tab) => stripQuery(tab.href)),
        ...(canAccessRoute(role, "/admin") ? ["/admin"] : []),
      ],
    });
  }

  if (canAccessRoute(role, "/admin/menu")) {
    items.push({
      href: "/admin/menu",
      label: "Menu",
      icon: "menu",
      matchPrefixes: ["/admin/menu"],
    });
  }

  const inventory = allowedTabs(role, inventoryTabDefs);
  if (inventory.length > 0 && inventory[0]) {
    items.push({
      href: inventory[0].href,
      label: "Inventory",
      icon: "inventory",
      matchPrefixes: inventory.map((tab) => stripQuery(tab.href)),
    });
  }

  if (canAccessRoute(role, "/admin/customers")) {
    items.push({
      href: "/admin/customers",
      label: "Customers",
      icon: "customers",
      matchPrefixes: ["/admin/customers"],
    });
  }

  const reports = allowedTabs(role, reportTabDefs);
  if (reports.length > 0 && reports[0]) {
    items.push({
      href: reports[0].href,
      label: "Reports",
      icon: "reports",
      matchPrefixes: reports.map((tab) => stripQuery(tab.href)),
    });
  }

  const team = allowedTabs(role, teamTabDefs);
  if (team.length > 0 && team[0]) {
    const singleAttendance =
      team.length === 1 && team[0].href === "/attendance";
    items.push({
      href: team[0].href,
      label: singleAttendance ? "Attendance" : "Team",
      icon: singleAttendance ? "attendance" : "team",
      matchPrefixes: team.map((tab) => stripQuery(tab.href)),
    });
  }

  // Restaurant name, GSTIN, FSSAI, address and phone: the owner only.
  if (canAccessRoute(role, "/admin/restaurant")) {
    items.push({
      href: "/admin/restaurant",
      label: "Settings",
      icon: "settings",
      matchPrefixes: ["/admin/restaurant"],
    });
  }

  return items;
}

export function sectionTabsForPath(
  role: StaffRole,
  pathname: string,
  searchTab: string | null,
): { label: string; value: string; options: NavTab[] } | null {
  const inventory = allowedTabs(role, inventoryTabDefs);
  if (
    inventory.length > 1 &&
    inventory.some((t) => pathMatchesNav(pathname, t.href))
  ) {
    const value = pathname.startsWith("/admin/purchasing")
      ? "/admin/purchasing"
      : searchTab === "count"
        ? "/admin/inventory?tab=count"
        : searchTab === "wastage"
          ? "/admin/inventory?tab=wastage"
          : "/admin/inventory";
    return { label: "Inventory", value, options: inventory };
  }

  const reports = allowedTabs(role, reportTabDefs);
  if (
    reports.length > 1 &&
    reports.some((t) => pathMatchesNav(pathname, t.href))
  ) {
    return {
      label: "Reports",
      value: longestMatchTab(pathname, reports),
      options: reports,
    };
  }

  const team = allowedTabs(role, teamTabDefs);
  if (team.length > 1 && team.some((t) => pathMatchesNav(pathname, t.href))) {
    return {
      label: "Team",
      value: longestMatchTab(pathname, team),
      options: team,
    };
  }

  return null;
}

export function linksForRole(
  role: StaffRole,
): { href: string; label: string }[] {
  const seen = new Set<string>();
  const combined: { href: string; label: string }[] = [
    ...sidebarItemsForRole(role).map((item) => ({
      href: item.href,
      label: item.label,
    })),
    ...allowedTabs(role, inventoryTabDefs),
    ...allowedTabs(role, reportTabDefs),
    ...allowedTabs(role, teamTabDefs),
    ...allowedTabs(role, tablesTabDefs),
    ...destinationsForRole(role).map((item) => ({
      href: item.href,
      label: item.label,
    })),
  ];
  return combined.filter((link) => {
    const key = `${link.href}:${link.label}`;
    if (seen.has(key)) {
      return false;
    }
    seen.add(key);
    return true;
  });
}
