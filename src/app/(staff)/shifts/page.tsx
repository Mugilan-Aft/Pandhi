import { Suspense } from "react";
import { cookies } from "next/headers";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { ShiftDesk } from "@/app/(staff)/shifts/shift-desk";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadShiftDesk } from "@/lib/shifts/actions";
import { createClient } from "@/lib/db/server";
import { PageLoader } from "@/components/staff/page-loader";

export default function ShiftsPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <ShiftsContent />
    </Suspense>
  );
}

async function ShiftsContent() {
  await connection();
  await requireStaff(ROUTE_ACCESS["/shifts"], "/shifts");
  const cookieStore = await cookies();
  const terminalId = cookieStore.get("pos-terminal")?.value ?? null;
  const db = await createClient();
  const terminals = await db.from("terminals").select("id, name").order("name");
  const selected =
    terminals.data?.find((terminal) => terminal.id === terminalId) ??
    terminals.data?.[0] ??
    null;
  if (!selected) {
    return (
      <VStack gap={3}>
        <Text>Add a terminal before opening a shift.</Text>
      </VStack>
    );
  }
  const loaded = await loadShiftDesk(selected.id);
  if ("error" in loaded && !("desk" in loaded)) {
    return (
      <VStack gap={3}>
        <Text>{loaded.error}</Text>
      </VStack>
    );
  }
  if (!("desk" in loaded)) {
    return (
      <VStack gap={3}>
        <Text>The shift could not be read.</Text>
      </VStack>
    );
  }
  return (
    <ShiftDesk
      terminalId={selected.id}
      terminalName={selected.name}
      initial={loaded.desk.openShift}
      initialChecklists={loaded.desk.checklists}
      canEditChecklists={loaded.desk.canEditChecklists}
    />
  );
}
