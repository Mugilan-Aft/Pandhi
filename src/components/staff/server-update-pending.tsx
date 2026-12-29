import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";

import { SectionCard } from "@/components/staff/section-card";
import type { StaffRole } from "@/lib/auth/nav";

/**
 * Shown instead of every staff screen when the database is older than this
 * build needs (docs/desktop-updates.md). Nothing runs until the server
 * update is applied; then a reload opens the app again.
 */
export function ServerUpdatePending({
  role,
  live,
  required,
}: {
  role: StaffRole;
  live: number;
  required: number;
}) {
  const isAdmin = role === "owner" || role === "manager";
  return (
    <VStack gap={3} padding={6}>
      <Heading level={1}>Server update pending</Heading>
      <Banner
        status="warning"
        title={
          isAdmin
            ? "This version of the app needs a newer database."
            : "This till is waiting for a server update."
        }
        description={
          isAdmin
            ? `The database is at schema ${live}; this app needs schema ${required}. Nothing can be billed on this till until the database update is applied.`
            : "Nothing can be billed on this till yet. Ask your admin."
        }
        container="section"
        collapsible={false}
      />
      {isAdmin ? (
        <SectionCard title="What to do">
          <VStack gap={2} hAlign="start">
            <Text>
              1. Apply the pending database migration to production (see
              docs/desktop-updates.md, Release order).
            </Text>
            <Text>2. Press Check again. The app opens when it is applied.</Text>
            <Button label="Check again" href="/" variant="primary" />
          </VStack>
        </SectionCard>
      ) : (
        <Button label="Check again" href="/" variant="secondary" />
      )}
    </VStack>
  );
}
