import { Heading, Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { CustomerTable } from "@/app/(customer)/t/[token]/table-order";
import { SectionCard } from "@/components/staff/section-card";
import { loadCustomerMenu } from "@/lib/customer/actions";

export const instant = false;

export default async function TablePage({
  params,
}: {
  params: Promise<{ token: string }>;
}) {
  await connection();
  const { token } = await params;
  const loaded = await loadCustomerMenu(token);

  if (!loaded.ok) {
    return (
      <VStack gap={2} padding={6}>
        <Heading level={1}>Table</Heading>
        <SectionCard title="Menu">
          <Text>This QR is not for ordering — please ask staff.</Text>
        </SectionCard>
      </VStack>
    );
  }

  return <CustomerTable token={token} menu={loaded.menu} />;
}
