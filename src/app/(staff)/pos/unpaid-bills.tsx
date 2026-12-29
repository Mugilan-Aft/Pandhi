"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { List, ListItem } from "@astryxdesign/core/List";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useEffect, useState } from "react";

import { AppDialog } from "@/components/staff/app-dialog";
import { createClient } from "@/lib/db/client";
import { formatPaise } from "@/lib/money/format";

type UnpaidBill = {
  id: string;
  billNo: string;
  totalPaise: number;
  detail: string;
};

const orderLabel: Record<string, string> = {
  dine_in: "Dine-in",
  takeaway: "Takeaway",
  delivery: "Delivery",
  aggregator: "Aggregator",
};

/**
 * Every bill that is saved and not paid yet. Bills are printed before
 * payment, so a takeaway bill can be open with no table to find it by.
 */
export function UnpaidBills({
  isOpen,
  onOpenChange,
  onOpenBill,
}: {
  isOpen: boolean;
  onOpenChange: (isOpen: boolean) => void;
  onOpenBill: (bill: {
    id: string;
    billNo: string;
    totalPaise: number;
  }) => void;
}) {
  return (
    <AppDialog
      isOpen={isOpen}
      onOpenChange={onOpenChange}
      title="Unpaid bills"
      width={480}
    >
      {/* Mounted only while open, so it always reads the bills afresh. */}
      {isOpen ? <UnpaidList onOpenBill={onOpenBill} /> : null}
    </AppDialog>
  );
}

function UnpaidList({
  onOpenBill,
}: {
  onOpenBill: (bill: UnpaidBill) => void;
}) {
  const [bills, setBills] = useState<UnpaidBill[] | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    void createClient()
      .from("bills")
      .select(
        "id, bill_no, revision_no, total_paise, order_type, service_area, printed_total_paise, dining_tables(name)",
      )
      .eq("status", "open")
      .gt("total_paise", 0)
      .order("created_at", { ascending: false })
      .limit(100)
      .then((result) => {
        if (cancelled) {
          return;
        }
        if (result.error) {
          setError("The unpaid bills could not be loaded. Try again.");
          return;
        }
        setBills(
          (result.data ?? []).map((bill) => ({
            id: bill.id,
            billNo: bill.bill_no,
            totalPaise: bill.total_paise,
            detail: [
              bill.dining_tables?.name
                ? `Table ${bill.dining_tables.name}`
                : bill.service_area === "non_ac"
                  ? "Non-AC"
                  : (orderLabel[bill.order_type] ?? bill.order_type),
              bill.printed_total_paise === null
                ? "Not printed"
                : bill.printed_total_paise === bill.total_paise
                  ? "Printed"
                  : "Changed after print",
              // Revised before payment, same number: Rev n.
              ...(bill.revision_no > 1 ? [`Rev ${bill.revision_no}`] : []),
            ].join(" · "),
          })),
        );
      });
    return () => {
      cancelled = true;
    };
  }, []);

  if (error) {
    return <Banner status="error" title={error} collapsible={false} />;
  }
  if (!bills) {
    return <Text role="status">Loading the unpaid bills…</Text>;
  }
  if (bills.length === 0) {
    return <Text>Every bill is paid.</Text>;
  }
  return (
    <VStack gap={2}>
      <List hasDividers aria-label="Unpaid bills">
        {bills.map((bill) => (
          <ListItem
            key={bill.id}
            label={bill.billNo}
            description={bill.detail}
            endContent={
              <Text hasTabularNumbers>{formatPaise(bill.totalPaise)}</Text>
            }
            onClick={() => onOpenBill(bill)}
          />
        ))}
      </List>
    </VStack>
  );
}
