import { Suspense } from "react";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { InventoryDesk } from "@/app/(staff)/admin/inventory/inventory-desk";
import { loadInventory } from "@/lib/inventory/actions";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { PageLoader } from "@/components/staff/page-loader";

export default function InventoryPage({
  searchParams,
}: {
  searchParams: Promise<{ tab?: string }>;
}) {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <InventoryContent searchParams={searchParams} />
    </Suspense>
  );
}

async function InventoryContent({
  searchParams,
}: {
  searchParams: Promise<{ tab?: string }>;
}) {
  await connection();
  await requireStaff(ROUTE_ACCESS["/admin/inventory"], "/admin/inventory");
  const query = await searchParams;
  const view =
    query.tab === "count" || query.tab === "wastage" ? query.tab : "items";
  const loaded = await loadInventory();
  if ("error" in loaded) {
    return (
      <VStack gap={3}>
        <Text>{loaded.error}</Text>
      </VStack>
    );
  }
  return <InventoryDesk snapshot={loaded.snapshot} view={view} />;
}
