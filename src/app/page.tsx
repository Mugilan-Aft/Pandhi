import { Suspense } from "react";
import { forbidden, redirect } from "next/navigation";
import { connection } from "next/server";

import { homeForRole, requireStaff } from "@/lib/auth/dal";
import { logAuthEvent } from "@/lib/auth/log";
import { PageLoader } from "@/components/staff/page-loader";

export default function HomePage() {
  return (
    <Suspense fallback={<PageLoader variant="screen" hasLogo />}>
      <HomeSession />
    </Suspense>
  );
}

async function HomeSession() {
  await connection();
  const staff = await requireStaff(undefined, "/");
  const home = homeForRole(staff.role);
  if (home === "/forbidden") {
    logAuthEvent({
      event: "forbidden",
      path: "/",
      role: staff.role,
      reason: "no_home_route",
    });
    forbidden();
  }
  logAuthEvent({
    event: "redirect",
    path: home,
    role: staff.role,
    reason: "role_home",
  });
  redirect(home);
  return null;
}
