import { Suspense } from "react";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import {
  PeoplePanel,
  type TeamPersonRow,
} from "@/app/(staff)/admin/staff/staff-form";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { ownerAreaIsOpen } from "@/lib/auth/owner-area";
import { OwnerArea, OwnerUnlock } from "@/components/staff/owner-area";
import { teamDirectorySchema } from "@/lib/auth/staff";
import { createClient } from "@/lib/db/server";
import { PageLoader } from "@/components/staff/page-loader";

export default function AdminStaffPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <AdminStaffContent />
    </Suspense>
  );
}

function formatLastSignIn(value: string | null, timeZone: string): string {
  if (!value) {
    return "Never";
  }
  const parsed = new Date(value);
  if (Number.isNaN(parsed.getTime())) {
    return "Never";
  }
  return new Intl.DateTimeFormat("en-IN", {
    timeZone,
    dateStyle: "medium",
    timeStyle: "short",
  }).format(parsed);
}

async function AdminStaffContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/staff"],
    "/admin/staff",
  );
  if (!(await ownerAreaIsOpen(staff.userId))) {
    return <OwnerUnlock />;
  }
  const db = await createClient();
  const [{ data: restaurant }, { data: rawDirectory, error }] =
    await Promise.all([
      db
        .from("restaurants")
        .select("timezone")
        .eq("id", staff.restaurantId)
        .maybeSingle(),
      db.schema("app").rpc("team_directory"),
    ]);

  if (error) {
    return (
      <VStack gap={3}>
        <Text>{error.message}</Text>
      </VStack>
    );
  }

  const parsed = teamDirectorySchema.safeParse(rawDirectory);
  if (!parsed.success) {
    return (
      <VStack gap={3}>
        <Text>Team directory could not be read.</Text>
      </VStack>
    );
  }

  const timeZone = restaurant?.timezone ?? "Asia/Kolkata";
  const people: TeamPersonRow[] = parsed.data.map((member) => ({
    ...member,
    lastSignInLabel: formatLastSignIn(member.lastSignInAt, timeZone),
  }));

  return (
    <OwnerArea>
      <PeoplePanel people={people} currentUserId={staff.userId} />
    </OwnerArea>
  );
}
