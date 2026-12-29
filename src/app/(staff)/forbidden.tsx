import { Suspense } from "react";
import { Button } from "@astryxdesign/core/Button";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { PageTitle } from "@/app/(staff)/staff-shell";
import { SectionCard } from "@/components/staff/section-card";
import { homeForRole, requireStaff } from "@/lib/auth/dal";

export default function StaffForbidden() {
  return (
    <VStack gap={2}>
      <PageTitle title="Not allowed" />
      <SectionCard title="Access">
        <Text>You do not have access to this page.</Text>
        <Suspense fallback={null}>
          <ForbiddenHomeLink />
        </Suspense>
      </SectionCard>
    </VStack>
  );
}

async function ForbiddenHomeLink() {
  await connection();
  const staff = await requireStaff();
  const home = homeForRole(staff.role);
  if (home === "/forbidden") {
    return <Button label="Back to sign in" href="/login" variant="secondary" />;
  }
  return <Button label="Go to my home page" href={home} variant="primary" />;
}
