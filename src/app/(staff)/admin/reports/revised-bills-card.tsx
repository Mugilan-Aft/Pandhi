"use client";

import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";
import type { RevisedBill } from "@/lib/reports/revision-actions";

/**
 * Bills revised before payment under the same number. A total that went
 * down, or many revisions, is what the owner should look at.
 */
export function RevisedBillsCard({
  rows,
  flagAfter,
  error,
}: {
  rows: RevisedBill[];
  flagAfter: number | null;
  error: string | null;
}) {
  return (
    <SectionCard title="Revised bills">
      <VStack gap={2}>
        <Text type="supporting">
          Printed bills changed before payment, under the same number. Each
          revision is kept with who made it, who approved it and why
          {flagAfter ? `. Flagged: revised more than ${flagAfter} times` : ""}.
        </Text>
        {error ? (
          <Text>{error}</Text>
        ) : rows.length === 0 ? (
          <Text>No bill was revised in these dates.</Text>
        ) : (
          <Table
            data={rows}
            idKey={(row) => row.billId}
            density="compact"
            columns={[
              { key: "billNo", header: "Bill" },
              {
                key: "revisions",
                header: "Revisions",
                renderCell: (row: RevisedBill) =>
                  row.isFlagged
                    ? `${row.revisions} · Flagged`
                    : String(row.revisions),
              },
              {
                key: "firstTotalPaise",
                header: "First total",
                renderCell: (row: RevisedBill) =>
                  formatPaise(row.firstTotalPaise),
              },
              {
                key: "lastTotalPaise",
                header: "Last total",
                renderCell: (row: RevisedBill) =>
                  formatPaise(row.lastTotalPaise),
              },
              {
                key: "changePaise",
                header: "Change",
                renderCell: (row: RevisedBill) =>
                  `${row.changePaise < 0 ? "Down" : "Up"} ${formatPaise(Math.abs(row.changePaise))}`,
              },
              {
                key: "revisedBy",
                header: "Revised by",
                renderCell: (row: RevisedBill) => row.revisedBy ?? "Staff",
              },
              { key: "status", header: "Status" },
            ]}
          />
        )}
      </VStack>
    </SectionCard>
  );
}
