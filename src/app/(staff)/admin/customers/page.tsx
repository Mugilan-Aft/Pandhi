import { Suspense } from "react";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { CustomersDesk } from "@/app/(staff)/admin/customers/customers-desk";
import { loadCustomers } from "@/lib/customers/actions";
import { createClient } from "@/lib/db/server";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { PageLoader } from "@/components/staff/page-loader";

export default function CustomersPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <CustomersContent />
    </Suspense>
  );
}

async function CustomersContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/customers"],
    "/admin/customers",
  );
  const db = await createClient();
  const [loaded, day] = await Promise.all([
    loadCustomers(),
    db.schema("app").rpc("business_day", {
      p_restaurant_id: staff.restaurantId,
      p_at: new Date().toISOString(),
    }),
  ]);
  const businessDate = typeof day.data === "string" ? day.data : "";
  if ("error" in loaded && !("directory" in loaded)) {
    return (
      <VStack gap={3}>
        <Text>{loaded.error}</Text>
      </VStack>
    );
  }
  if (!("directory" in loaded)) {
    return (
      <VStack gap={3}>
        <Text>The customer list could not be read.</Text>
      </VStack>
    );
  }
  return (
    <CustomersDesk
      directory={loaded.directory}
      isOwner={staff.role === "owner"}
      businessDate={businessDate}
    />
  );
}
