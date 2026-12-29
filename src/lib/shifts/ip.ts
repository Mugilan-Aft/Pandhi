import "server-only";

import { headers } from "next/headers";

export async function clientIp(): Promise<string | null> {
  const headerStore = await headers();
  const forwarded = headerStore.get("x-forwarded-for");
  const first = forwarded?.split(",")[0]?.trim();
  return first || headerStore.get("x-real-ip");
}
