import { z } from "zod";

import type { StaffRole } from "@/lib/auth/nav";

export const staffRoles = [
  "owner",
  "manager",
  "cashier",
  "captain",
  "kitchen",
  "inventory",
] as const satisfies readonly StaffRole[];

/**
 * Roles a new person can get. "captain" and "kitchen" stay valid roles in
 * the database for existing accounts, but their screens are gone, so they
 * are no longer offered.
 */
export const assignableStaffRoles = [
  "owner",
  "manager",
  "cashier",
  "inventory",
] as const satisfies readonly StaffRole[];

/** Roles to offer for one person: an old role they have is kept in the list. */
export function rolesToOffer(current: StaffRole): StaffRole[] {
  return assignableStaffRoles.some((role) => role === current)
    ? [...assignableStaffRoles]
    : [...assignableStaffRoles, current];
}

export const roleLabel: Record<StaffRole, string> = {
  owner: "Owner",
  manager: "Manager",
  cashier: "Cashier",
  captain: "Captain",
  kitchen: "Kitchen",
  inventory: "Inventory",
};

export const roleDescription: Record<StaffRole, string> = {
  owner:
    "Full restaurant access: billing, menu, reports, settings, and team accounts.",
  manager:
    "Runs shifts, menu, inventory, reports, voids, and attendance corrections.",
  cashier:
    "Operates POS register, bills, payments, shifts, and day-to-day expenses.",
  captain: "Takes table orders, fires KOTs, and manages floor tables.",
  kitchen: "Kitchen team. Marks attendance; orders reach them on paper.",
  inventory: "Manages stock counts, wastage, and vendor purchasing.",
};

export const createStaffSchema = z.object({
  displayName: z
    .string()
    .trim()
    .min(1, "Enter a name.")
    .max(80, "Name must be 80 characters or fewer."),
  // Neon Auth stores emails in lower case.
  email: z
    .string()
    .trim()
    .toLowerCase()
    .pipe(z.email("Enter a valid email address.")),
  password: z
    .string()
    .min(8, "Temporary password must be at least 8 characters."),
  role: z.enum(assignableStaffRoles),
});

export const updateStaffSchema = z.object({
  staffId: z.uuid(),
  displayName: z
    .string()
    .trim()
    .min(1, "Enter a name.")
    .max(80, "Name must be 80 characters or fewer."),
  role: z.enum(staffRoles),
  active: z.boolean(),
});

export const deleteStaffSchema = z.object({ staffId: z.uuid() });

/** What app.delete_staff_member returns. */
export const deletedStaffSchema = z.object({
  outcome: z.enum(["archived", "deleted"]),
  user_id: z.uuid(),
});

export const resetPasswordSchema = z.object({
  userId: z.uuid(),
  password: z
    .string()
    .min(8, "Temporary password must be at least 8 characters."),
});

export const teamMemberSchema = z
  .object({
    id: z.uuid(),
    userId: z.uuid(),
    displayName: z.string(),
    email: z.string(),
    role: z.enum(staffRoles),
    active: z.boolean(),
    lastSignInAt: z.string().nullable(),
    hasPin: z.boolean(),
  })
  .strict();

export const teamDirectorySchema = z.array(teamMemberSchema);

export type TeamMember = z.infer<typeof teamMemberSchema>;

/** Prefer stored display_name; fall back to role label if blank. */
export function staffDisplayLabel(
  displayName: string | null | undefined,
  role: StaffRole,
): string {
  const trimmed = displayName?.trim() ?? "";
  return trimmed.length > 0 ? trimmed : roleLabel[role];
}
