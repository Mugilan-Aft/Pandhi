import { describe, expect, it } from "vitest";

import { APP_ICON_NAMES, categoryIcon } from "@/components/icons/app-icon";
import { sidebarItemsForRole } from "@/lib/auth/nav";

describe("icon system", () => {
  it("gives every sidebar destination its own icon", () => {
    for (const role of ["owner", "manager", "cashier"] as const) {
      const items = sidebarItemsForRole(role);
      const icons = items.map((item) => item.icon);
      expect(new Set(icons).size).toBe(icons.length);
      for (const icon of icons) {
        expect(APP_ICON_NAMES).toContain(icon);
      }
    }
  });

  it("never uses the cogwheel for anything but Settings", () => {
    const owner = sidebarItemsForRole("owner");
    expect(owner.filter((item) => item.icon === "settings")).toEqual([
      expect.objectContaining({ label: "Settings" }),
    ]);
  });

  it("picks a dish icon from the category name", () => {
    expect(categoryIcon("Cool drinks")).toBe("drink");
    expect(categoryIcon("Fresh Juice")).toBe("drink");
    expect(categoryIcon("Desserts")).toBe("dessert");
    expect(categoryIcon("Ice cream")).toBe("dessert");
    expect(categoryIcon("Mains")).toBe("cutlery");
    expect(categoryIcon(null)).toBe("cutlery");
  });
});
