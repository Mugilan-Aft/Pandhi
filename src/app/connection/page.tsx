import { Center } from "@astryxdesign/core/Center";
import { Link } from "@astryxdesign/core/Link";
import { VStack } from "@astryxdesign/core/Stack";
import { notFound } from "next/navigation";

import { ConnectionReport } from "@/components/connection-report";
import { dataProxyEnabled } from "@/lib/db/data-proxy";

/** The till's connection check, open without signing in. Desktop only. */
export default function ConnectionPage() {
  if (!dataProxyEnabled()) {
    notFound();
  }
  return (
    <Center role="main" axis="both" padding={6}>
      <VStack gap={3}>
        <ConnectionReport />
        <Link href="/login">Back to sign in</Link>
      </VStack>
    </Center>
  );
}
