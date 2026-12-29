import "server-only";

import { cookies } from "next/headers";
import { z } from "zod";

import { createAdminClient } from "@/lib/db/admin";
import { logoUrl } from "@/lib/restaurant/logo";

/**
 * Which restaurant this computer belongs to, remembered at sign-in so the
 * sign-in page can show its name and logo. Only an id, not a secret.
 */
export const SHOP_COOKIE = "pos-shop";

export async function rememberShop(restaurantId: string) {
  const cookieStore = await cookies();
  cookieStore.set(SHOP_COOKIE, restaurantId, {
    httpOnly: true,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    path: "/",
    maxAge: 60 * 60 * 24 * 365,
  });
}

/** The remembered shop's name and logo, for the sign-in page. */
export async function rememberedShop(): Promise<{
  name: string;
  logoUrl: string | null;
} | null> {
  const cookieStore = await cookies();
  const id = z.uuid().safeParse(cookieStore.get(SHOP_COOKIE)?.value);
  if (!id.success) {
    return null;
  }
  try {
    const admin = createAdminClient();
    const { data } = await admin
      .from("restaurants")
      .select("name, logo_path")
      .eq("id", id.data)
      .maybeSingle();
    const shop = data as { name: string; logo_path: string | null } | null;
    return shop ? { name: shop.name, logoUrl: logoUrl(shop.logo_path) } : null;
  } catch {
    // The sign-in page works without the name and logo.
    return null;
  }
}
