import { Suspense } from "react";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { ReportDesk } from "@/app/(staff)/admin/reports/report-desk";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { loadExceptions, loadReportDirectory } from "@/lib/reports/actions";
import { loadRevisedBills } from "@/lib/reports/revision-actions";
import { createClient } from "@/lib/db/server";
import { PageLoader } from "@/components/staff/page-loader";

export default function ReportsPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <ReportsContent />
    </Suspense>
  );
}

async function ReportsContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/reports"],
    "/admin/reports",
  );
  const directory = await loadReportDirectory();
  if (!("directory" in directory) || !directory.directory) {
    return (
      <VStack gap={3}>
        <Text>
          {"error" in directory
            ? directory.error
            : "Reports could not be read."}
        </Text>
      </VStack>
    );
  }
  const db = await createClient();
  const { data } = await db.schema("app").rpc("business_day", {
    p_restaurant_id: staff.restaurantId,
    p_at: new Date().toISOString(),
  });

  const businessDate = typeof data === "string" ? data : "";
  const [initialExceptions, initialRevised] = businessDate
    ? await Promise.all([
        loadExceptions({ from: businessDate, to: businessDate }),
        loadRevisedBills({ from: businessDate, to: businessDate }),
      ])
    : [
        { summary: null, error: "Exceptions could not be read." },
        {
          rows: [],
          flagAfter: null,
          error: "Revised bills could not be read.",
        },
      ];

  return (
    <VStack gap={3}>
      <Text>
        Totals are calculated in the restaurant timezone. Only settled bills
        count as sales.
      </Text>
      <ReportDesk
        directory={directory.directory}
        businessDate={businessDate}
        initialExceptions={initialExceptions}
        initialRevised={initialRevised}
      />
    </VStack>
  );
}
