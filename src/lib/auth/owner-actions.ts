"use server";

import { z } from "zod";

import { requireStaff } from "@/lib/auth/dal";
import { checkOwnPassword } from "@/lib/auth/own-password";
import { openOwnerArea, ownerAreaIsOpen } from "@/lib/auth/owner-area";

const passwordSchema = z.object({ password: z.string().min(1).max(200) });

const problems = {
  wrong: "That password is not right.",
  limited: "Too many wrong passwords. Wait a few minutes and try again.",
  unavailable: "The password could not be checked. Try again.",
} as const;

/** Opens the owner's screens with the owner's own password. */
export async function unlockOwnerArea(input: {
  password: string;
}): Promise<{ error: string | null }> {
  const staff = await requireStaff(["owner"]);
  const parsed = passwordSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Enter your password." };
  }
  const answer = await checkOwnPassword(staff.userId, parsed.data.password);
  if (answer !== "ok") {
    return { error: problems[answer] };
  }
  await openOwnerArea(staff.userId);
  return { error: null };
}

/** Renews the time while the owner works there. It never opens them. */
export async function keepOwnerAreaOpen(): Promise<boolean> {
  const staff = await requireStaff(["owner"]);
  if (!(await ownerAreaIsOpen(staff.userId))) {
    return false;
  }
  await openOwnerArea(staff.userId);
  return true;
}
