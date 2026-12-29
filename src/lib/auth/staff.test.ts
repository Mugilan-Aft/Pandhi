import { describe, expect, it } from "vitest";

import {
  assignableStaffRoles,
  createStaffSchema,
  resetPasswordSchema,
  roleDescription,
  rolesToOffer,
  staffDisplayLabel,
  staffRoles,
  updateStaffSchema,
} from "@/lib/auth/staff";

describe("staff schemas and helpers", () => {
  it("offers only the roles that have work to do in the app", () => {
    expect(assignableStaffRoles).toEqual([
      "owner",
      "manager",
      "cashier",
      "inventory",
    ]);
    for (const role of ["kitchen", "captain"]) {
      expect(
        createStaffSchema.safeParse({
          displayName: "Asha Rao",
          email: "asha@example.test",
          password: "temp-password-1",
          role,
        }).success,
      ).toBe(false);
    }
  });

  it("keeps the role of somebody who already has an old one", () => {
    expect(rolesToOffer("cashier")).toEqual(assignableStaffRoles);
    expect(rolesToOffer("kitchen")).toEqual([
      ...assignableStaffRoles,
      "kitchen",
    ]);
    expect(
      updateStaffSchema.safeParse({
        staffId: "11111111-1111-4111-8111-11111111aa01",
        displayName: "Ravi Kumar",
        role: "kitchen",
        active: true,
      }).success,
    ).toBe(true);
  });

  it("needs a name, an email, a password and a role, and no PIN", () => {
    for (const role of assignableStaffRoles) {
      expect(
        createStaffSchema.safeParse({
          displayName: "Asha Rao",
          email: "asha@example.test",
          password: "temp-password-1",
          role,
        }).success,
      ).toBe(true);
    }
  });

  it("provides a non-empty one-line description for every role", () => {
    for (const role of staffRoles) {
      expect(roleDescription[role].trim().length).toBeGreaterThan(10);
      expect(roleDescription[role]).not.toContain("\n");
    }
  });

  it("validates edit and password reset payloads", () => {
    const id = "11111111-1111-4111-8111-11111111aa01";
    expect(
      updateStaffSchema.safeParse({
        staffId: id,
        displayName: "Ravi Kumar",
        role: "manager",
        active: true,
      }).success,
    ).toBe(true);
    expect(
      resetPasswordSchema.safeParse({ userId: id, password: "short" }).success,
    ).toBe(false);
    expect(
      resetPasswordSchema.safeParse({ userId: id, password: "new-password-1" })
        .success,
    ).toBe(true);
  });

  it("falls back to role label only when displayName is empty", () => {
    expect(staffDisplayLabel("Priya Nair", "cashier")).toBe("Priya Nair");
    expect(staffDisplayLabel("   ", "kitchen")).toBe("Kitchen");
    expect(staffDisplayLabel(null, "owner")).toBe("Owner");
  });
});
