import { Suspense } from "react";
import { cookies } from "next/headers";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { ExpensesDesk } from "@/app/(staff)/admin/expenses/expenses-desk";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadExpenses } from "@/lib/expenses/actions";
import { loadShiftDesk } from "@/lib/shifts/actions";
import { PageLoader } from "@/components/staff/page-loader";

export default function ExpensesPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <ExpensesContent />
    </Suspense>
  );
}

async function ExpensesContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/expenses"],
    "/admin/expenses",
  );
  const cookieStore = await cookies();
  const terminalId = cookieStore.get("pos-terminal")?.value ?? null;
  const loaded = await loadExpenses();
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
        <Text>Expenses could not be read.</Text>
      </VStack>
    );
  }
  const shift = terminalId ? await loadShiftDesk(terminalId) : null;
  const shiftId =
    shift && "desk" in shift ? (shift.desk.openShift?.shiftId ?? null) : null;
  return (
    <ExpensesDesk
      initial={loaded.directory}
      isManager={staff.role === "owner" || staff.role === "manager"}
      shiftId={shiftId}
    />
  );
}
