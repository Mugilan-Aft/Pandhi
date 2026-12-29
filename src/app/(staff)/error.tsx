"use client";

import { Reconnecting } from "@/components/staff/reconnecting";

/** A staff page that could not load. The staff frame stays; the page retries. */
export default function StaffError({ retry }: { retry: () => void }) {
  return <Reconnecting retry={retry} />;
}
