import "server-only";

import { cookies, headers } from "next/headers";
import { redirect } from "next/navigation";

import { requireStaff, type StaffContext } from "@/lib/auth/dal";
import {
  makeOwnerSeal,
  OWNER_SEAL_COOKIE,
  ownerSealHolds,
} from "@/lib/auth/owner-seal";
import { OWNER_IDLE_MS } from "@/lib/auth/owner-times";

/** The screens only the owner may open. */
const OWNER_PAGES = ["/admin/restaurant", "/admin/staff"];

function secret(): string {
  return process.env.SUPABASE_SERVICE_ROLE_KEY ?? "";
}

/** The owner proved who they are: their screens stay open while used. */
export async function openOwnerArea(userId: string): Promise<void> {
  (await cookies()).set(OWNER_SEAL_COOKIE, makeOwnerSeal(userId, secret()), {
    httpOnly: true,
    secure: true,
    sameSite: "strict",
    path: "/",
    maxAge: OWNER_IDLE_MS / 1000,
  });
}

export async function ownerAreaIsOpen(userId: string): Promise<boolean> {
  const seal = (await cookies()).get(OWNER_SEAL_COOKIE)?.value;
  return ownerSealHolds(seal, userId, secret());
}

/**
 * For every action on the owner's screens. Closed screens send the browser
 * to the page again, which asks for the password.
 */
export async function requireOwnerArea(): Promise<StaffContext> {
  const staff = await requireStaff(["owner"]);
  if (!(await ownerAreaIsOpen(staff.userId))) {
    const path = (await headers()).get("x-pathname") ?? "";
    redirect(OWNER_PAGES.includes(path) ? path : "/admin/staff");
  }
  return staff;
}
