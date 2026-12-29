import { Suspense } from "react";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { BulkBillsDesk } from "@/app/(staff)/admin/reports/bills/bulk-bills";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { createClient } from "@/lib/db/server";
import { PageLoader } from "@/components/staff/page-loader";

export default function BulkBillsPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <BulkContent />
    </Suspense>
  );
}

async function BulkContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/reports/bills"],
    "/admin/reports/bills",
  );
  const db = await createClient();
  const { data } = await db.schema("app").rpc("business_day", {
    p_restaurant_id: staff.restaurantId,
    p_at: new Date().toISOString(),
  });
  const role =
    staff.role === "manager" || staff.role === "cashier" ? staff.role : "owner";

  return (
    <VStack gap={3}>
      <Text>Settled bills for the business dates you choose.</Text>
      <BulkBillsDesk
        businessDate={typeof data === "string" ? data : ""}
        role={role}
      />
    </VStack>
  );
}
