import { Suspense } from "react";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { PoPrint } from "@/app/(staff)/admin/purchasing/[id]/po-print";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadPurchaseOrder } from "@/lib/purchasing/actions";
import { PageLoader } from "@/components/staff/page-loader";

export default function PurchaseOrderPage({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <PurchaseOrderContent params={params} />
    </Suspense>
  );
}

async function PurchaseOrderContent({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  await connection();
  const { id } = await params;
  await requireStaff(
    ROUTE_ACCESS["/admin/purchasing"],
    `/admin/purchasing/${id}`,
  );
  const loaded = await loadPurchaseOrder(id);
  if ("error" in loaded) {
    return (
      <VStack gap={3}>
        <Text>{loaded.error}</Text>
      </VStack>
    );
  }
  return <PoPrint document={loaded.document} />;
}
