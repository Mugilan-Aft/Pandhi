import { Suspense } from "react";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { DashboardBoardView } from "@/app/(staff)/admin/dashboard/board";
import { DashboardSkeleton } from "@/app/(staff)/admin/dashboard/dashboard-skeleton";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { ExceptionsCard } from "@/app/(staff)/admin/reports/exceptions-card";
import { createClient } from "@/lib/db/server";
import { loadDashboardBoard, loadExceptions } from "@/lib/reports/actions";

export default function DashboardPage() {
  return (
    <Suspense fallback={<DashboardSkeleton />}>
      <DashboardContent />
    </Suspense>
  );
}

async function DashboardContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/dashboard"],
    "/admin/dashboard",
  );
  const loaded = await loadDashboardBoard({
    range: "day",
    from: null,
    to: null,
  });
  if (!("board" in loaded) || !loaded.board) {
    return (
      <VStack gap={2}>
        <Text>
          {"error" in loaded
            ? loaded.error
            : "The dashboard could not be read."}
        </Text>
      </VStack>
    );
  }

  // Exceptions for today's business day, under the board.
  const db = await createClient();
  const { data: today } = await db.schema("app").rpc("business_day", {
    p_restaurant_id: staff.restaurantId,
    p_at: new Date().toISOString(),
  });
  const exceptions =
    typeof today === "string"
      ? await loadExceptions({ from: today, to: today })
      : { summary: null, error: "Exceptions could not be read." };

  return (
    <VStack gap={4}>
      <DashboardBoardView initial={loaded.board} />
      <ExceptionsCard
        title="Exceptions today"
        rows={exceptions.summary?.rows ?? []}
        error={exceptions.error}
      />
    </VStack>
  );
}
