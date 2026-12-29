"use client";

import { announceAuthChange } from "@/lib/auth/auth-channel";
import { clearAllRestaurantDrafts } from "@/lib/pos/cart-storage";
import { forgetToken } from "@/lib/db/client";
import { closeLiveClient } from "@/lib/live/client";

export const SIGN_OUT_EVENT = "pos:sign-out";

/**
 * Tears down client-side caches, drafts, and Realtime channels before server
 * sign-out redirects away from private routes.
 */
export async function clearClientSessionState(): Promise<void> {
  if (typeof window !== "undefined") {
    window.dispatchEvent(new Event(SIGN_OUT_EVENT));
  }
  announceAuthChange({ type: "signed-out" });

  try {
    closeLiveClient();
  } catch {
    // Ignore Realtime teardown errors so sign-out never blocks.
  }
  forgetToken();

  clearAllRestaurantDrafts();

  if (typeof window !== "undefined" && "caches" in window) {
    try {
      const names = await window.caches.keys();
      await Promise.all(names.map((name) => window.caches.delete(name)));
    } catch {
      // Ignore Cache Storage access errors.
    }
  }
}
