"use client";

import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { useState } from "react";

import { AppDialog } from "@/components/staff/app-dialog";
import { variantLabel } from "@/lib/menu/variant-label";
import { formatPaise } from "@/lib/money/format";
import {
  loadBillRevisions,
  type BillRevision,
} from "@/lib/reports/revision-actions";

/** The revisions of one bill, oldest first: lines, totals, who and why. */
export function RevisionHistoryButton({
  billId,
  billNo,
}: {
  billId: string;
  billNo: string;
}) {
  const [revisions, setRevisions] = useState<BillRevision[] | null>(null);
  const [message, setMessage] = useState<string | null>(null);

  async function open() {
    const loaded = await loadBillRevisions(billId);
    setMessage(loaded.error);
    setRevisions(loaded.revisions);
  }

  return (
    <>
      <Button
        label="Revisions"
        variant="secondary"
        onClick={() => void open()}
      />
      <AppDialog
        isOpen={revisions !== null}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setRevisions(null);
          }
        }}
        width={520}
        title={`Revisions of ${billNo}`}
      >
        <VStack gap={3}>
          {message ? <Text>{message}</Text> : null}
          {revisions && revisions.length === 0 && !message ? (
            <Text>This bill was never revised.</Text>
          ) : null}
          {(revisions ?? []).map((revision) => (
            <VStack key={revision.revisionNo} gap={1}>
              <Heading level={3}>
                {revision.revisionNo === 1
                  ? "Rev 1, as first printed"
                  : `Rev ${revision.revisionNo}`}
                {" · "}
                {formatPaise(revision.totalPaise)}
              </Heading>
              <Text type="supporting">
                {new Date(revision.createdAt).toLocaleString("en-IN")} ·{" "}
                {revision.editedBy}
                {revision.approvedBy &&
                revision.approvedBy !== revision.editedBy
                  ? `, approved by ${revision.approvedBy}`
                  : ""}
                {revision.previousTotalPaise !== null
                  ? ` · was ${formatPaise(revision.previousTotalPaise)}`
                  : ""}
              </Text>
              {revision.reason ? <Text>Why: {revision.reason}</Text> : null}
              {revision.lines.map((line, index) => (
                <Text key={`${revision.revisionNo}-${index}`}>
                  {line.qty} × {line.itemName} {variantLabel(line.variantName)}
                </Text>
              ))}
            </VStack>
          ))}
        </VStack>
      </AppDialog>
    </>
  );
}
