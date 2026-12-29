import { Suspense, type ReactNode } from "react";
import { cookies } from "next/headers";
import { connection } from "next/server";

import { StaffShell } from "@/app/(staff)/staff-shell";
import { isOfflineSession, requireStaff } from "@/lib/auth/dal";
import { degradedDescription } from "@/lib/auth/resilience";
import { getSessionUser } from "@/lib/auth/session";
import { createReadClient } from "@/lib/db/server";
import { networkCauseForBanner } from "@/lib/network-self-test";
import { schemaCheckSnapshot } from "@/lib/schema-status";
import { ServerUpdatePending } from "@/components/staff/server-update-pending";
import { brandFromSettings } from "@/themes/restaurant";
import { PageLoader } from "@/components/staff/page-loader";

export default function StaffLayout({ children }: { children: ReactNode }) {
  return (
    <Suspense fallback={<PageLoader variant="screen" hasLogo />}>
      <StaffFrame>{children}</StaffFrame>
    </Suspense>
  );
}

async function StaffFrame({ children }: { children: ReactNode }) {
  await connection();
  const staff = await requireStaff();
  // An app build newer than the database must not run on it
  // (docs/desktop-updates.md). Unknown (offline) lets the till work.
  const schema = schemaCheckSnapshot();
  if (schema.state === "pending") {
    return (
      <ServerUpdatePending
        role={staff.role}
        live={schema.live}
        required={schema.required}
      />
    );
  }
  const db = await createReadClient(staff.userId);
  const [{ data: restaurant }, { data: terminals }, session] =
    await Promise.all([
      db
        .from("restaurants")
        .select("name, logo_path, brand")
        .eq("id", staff.restaurantId)
        .maybeSingle(),
      db
        .from("terminals")
        .select("id, name")
        .eq("restaurant_id", staff.restaurantId)
        .order("name"),
      getSessionUser(),
    ]);
  const cookieStore = await cookies();
  const selectedTerminalId = cookieStore.get("pos-terminal")?.value ?? null;
  const brand = brandFromSettings(
    restaurant?.brand,
    restaurant?.logo_path ?? null,
  );

  return (
    <StaffShell
      restaurantId={staff.restaurantId}
      restaurantName={restaurant?.name ?? "Restaurant"}
      logo={brand.logo}
      primary={brand.primary}
      accent={brand.accent}
      role={staff.role}
      userId={staff.userId}
      staffName={staff.displayName}
      staffEmail={session.user?.email ?? null}
      startsOffline={await isOfflineSession()}
      authDegraded={session.degraded}
      authDegradedDescription={
        session.degraded
          ? degradedDescription(networkCauseForBanner(process.env))
          : undefined
      }
      terminals={terminals ?? []}
      selectedTerminalId={selectedTerminalId}
      navCollapsed={cookieStore.get("pos-nav")?.value === "collapsed"}
    >
      {children}
    </StaffShell>
  );
}
