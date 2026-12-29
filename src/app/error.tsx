"use client";

import { Reconnecting } from "@/components/staff/reconnecting";

/**
 * Errors from a route group's own layout. `(staff)/error.tsx` does not wrap
 * `(staff)/layout.tsx`, so when the layout cannot reach Neon Auth (it throws
 * AuthUnavailableError rather than signing the cashier out) this boundary
 * shows "Reconnecting..." and retries.
 */
export default function AppError({ retry }: { retry: () => void }) {
  return <Reconnecting retry={retry} />;
}
