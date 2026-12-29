"use client";

import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";

import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";
import {
  exceptionCell,
  exceptionKinds,
  type ExceptionRow,
} from "@/lib/reports/schema";

function cellText(
  row: ExceptionRow,
  kind: (typeof exceptionKinds)[number]["key"],
) {
  const { count, paise } = exceptionCell(row, kind);
  return count === 0 ? "None" : `${count} · ${formatPaise(paise)}`;
}

/**
 * Exceptions: what each staff member discounted, edited, deleted, returned,
 * refunded, wasted, took by UPI without a UTR, or settled after the printed
 * total changed. Nothing stops these, so the owner reads them here.
 */
export function ExceptionsCard({
  title = "Exceptions",
  rows,
  error,
}: {
  title?: string;
  rows: ExceptionRow[];
  error?: string | null;
}) {
  return (
    <SectionCard title={title}>
      <VStack gap={2}>
        <Text type="supporting">
          Per staff member: how many times, and the amount. Each one is in the
          audit log with the time and the reason. For bills changed after print,
          the amount is how much less was paid than on the printed bill.
        </Text>
        {error ? (
          <Text>{error}</Text>
        ) : rows.length === 0 ? (
          <Text>
            No discounts, edits, deletes, returns, refunds, wastage, UPI without
            UTR or bills changed after print.
          </Text>
        ) : (
          <Table
            data={rows}
            idKey={(row) => row.staffId ?? row.name}
            density="compact"
            columns={[
              { key: "name", header: "Staff" },
              ...exceptionKinds.map((kind) => ({
                key: kind.key,
                header: kind.label,
                renderCell: (row: ExceptionRow) => cellText(row, kind.key),
              })),
            ]}
          />
        )}
      </VStack>
    </SectionCard>
  );
}
