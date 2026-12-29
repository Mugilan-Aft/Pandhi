import { Suspense } from "react";
import { connection } from "next/server";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { AttendanceBoard } from "@/app/(staff)/attendance/attendance-desk";
import { loadAttendance } from "@/lib/attendance/actions";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { PageLoader } from "@/components/staff/page-loader";

export default function AttendancePage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <AttendanceContent />
    </Suspense>
  );
}

async function AttendanceContent() {
  await connection();
  const staff = await requireStaff(ROUTE_ACCESS["/attendance"], "/attendance");
  const loaded = await loadAttendance();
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
        <Text>Attendance could not be read.</Text>
      </VStack>
    );
  }
  return (
    <AttendanceBoard
      initial={loaded.desk}
      isManager={staff.role === "owner" || staff.role === "manager"}
    />
  );
}
