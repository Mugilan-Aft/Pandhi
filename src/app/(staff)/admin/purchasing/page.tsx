import { Suspense } from "react";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { PurchasingDesk } from "@/app/(staff)/admin/purchasing/purchasing-desk";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadPurchasing } from "@/lib/purchasing/actions";
import { PageLoader } from "@/components/staff/page-loader";

export default function PurchasingPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <PurchasingContent />
    </Suspense>
  );
}

async function PurchasingContent() {
  await connection();
  await requireStaff(ROUTE_ACCESS["/admin/purchasing"], "/admin/purchasing");
  const loaded = await loadPurchasing();
  if ("error" in loaded) {
    return (
      <VStack gap={3}>
        <Text>{loaded.error}</Text>
      </VStack>
    );
  }
  return <PurchasingDesk snapshot={loaded.snapshot} />;
}
