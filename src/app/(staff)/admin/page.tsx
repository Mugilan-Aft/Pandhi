import { Suspense } from "react";
import { redirect } from "next/navigation";
import { connection } from "next/server";

import { requireStaff } from "@/lib/auth/dal";
import { logAuthEvent } from "@/lib/auth/log";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { PageLoader } from "@/components/staff/page-loader";

export default function AdminPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <AdminContent />
    </Suspense>
  );
}

async function AdminContent() {
  await connection();
  const staff = await requireStaff(ROUTE_ACCESS["/admin"], "/admin");
  logAuthEvent({
    event: "redirect",
    path: "/admin/floors",
    role: staff.role,
    reason: "admin_default",
  });
  redirect("/admin/floors");
  return null;
}
