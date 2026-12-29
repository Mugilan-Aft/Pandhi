"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { useState } from "react";
import { createPortal } from "react-dom";

import { BillControls, type BillActorRole } from "@/app/(staff)/bill-controls";
import { PrintKot } from "@/app/(staff)/pos/print-kot";
import { RefundForm } from "@/app/(staff)/pos/refund-form";
import { SectionCard } from "@/components/staff/section-card";
import { listKots, type KotSlip } from "@/lib/kitchen/actions";
import { formatPaise } from "@/lib/money/format";
import { loadReceipt, recordBillPrint, type Receipt } from "@/lib/pos/actions";
import { PRINT_PAPER, requestPrint } from "@/lib/pos/print-bridge";
import { printsKot } from "@/lib/pos/kot-print";
import {
  RECEIPT_COLS_80,
  formatKotSlip,
  formatReceiptSlip,
} from "@/lib/pos/receipt-slip";
import { canPerformBillAction } from "@/lib/pos/register-helpers";
import { loadBulkBills } from "@/lib/reports/actions";
import type { BulkBills } from "@/lib/reports/schema";

import "./print.css";
import { variantLabel } from "@/lib/menu/variant-label";
import { AppDialog } from "@/components/staff/app-dialog";
import { RevisionHistoryButton } from "@/app/(staff)/admin/reports/bills/revision-history";
import { DateField } from "@/components/staff/date-field";

type BulkBillRow = BulkBills["bills"][number];

function toReceipt(pack: BulkBills, bill: BulkBillRow): Receipt {
  return {
    restaurantName: pack.restaurantName,
    legalName: pack.legalName ?? null,
    address: pack.address,
    phone: pack.phone ?? null,
    gstin: pack.gstin,
    fssai: pack.fssai,
    billId: bill.billId,
    billNo: bill.billNo,
    note: bill.note ?? null,
    tableName: bill.tableName ?? null,
    orderType: bill.orderType,
    subtotalPaise: bill.subtotalPaise ?? bill.totalPaise + bill.discountPaise,
    discountPaise: bill.discountPaise,
    roundOffPaise: bill.roundOffPaise ?? 0,
    totalPaise: bill.totalPaise,
    taxablePaise: Number(bill.taxBreakup.taxable_paise ?? 0),
    cgstPaise: Number(bill.taxBreakup.cgst_paise ?? 0),
    sgstPaise: Number(bill.taxBreakup.sgst_paise ?? 0),
    igstPaise: Number(bill.taxBreakup.igst_paise ?? 0),
    lines: bill.lines.map((line) => ({
      kind: line.kind ?? "item",
      itemName: line.name,
      variantName: line.variant,
      qty: line.qty,
      note: line.note ?? null,
      lineTotalPaise: line.amountPaise,
      stationName: null,
    })),
    payments: (bill.payments ?? []).map((payment) => ({
      id: payment.id,
      method: payment.method,
      amountPaise: payment.amountPaise,
      providerPaymentId: payment.providerPaymentId,
    })),
  };
}

export function BulkBillsDesk({
  businessDate,
  role,
}: {
  businessDate: string;
  role: BillActorRole;
}) {
  const [from, setFrom] = useState(businessDate);
  const [to, setTo] = useState(businessDate);
  const [pack, setPack] = useState<BulkBills | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [reprinting, setReprinting] = useState<string | null>(null);
  const [printStatus, setPrintStatus] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);

  /** Re-sends a settled bill to the bill printer, as Order complete's Reprint does. */
  async function reprintBill(bill: BulkBillRow) {
    setPrintStatus(null);
    setReprinting(bill.billId);
    const loaded = await loadReceipt(bill.billId);
    if (!loaded.receipt) {
      setReprinting(null);
      setPrintStatus({
        status: "error",
        message: loaded.error ?? `Bill ${bill.billNo} could not be loaded.`,
      });
      return;
    }
    const printed = await requestPrint({
      kind: "bill",
      paper: PRINT_PAPER,
      billId: bill.billId,
      text: formatReceiptSlip(loaded.receipt, {
        cols: loaded.receipt.receiptCols ?? RECEIPT_COLS_80,
      }),
    });
    // Every print is in the audit log, reprints too.
    const logged = await recordBillPrint({
      billId: bill.billId,
      totalPaise: loaded.receipt.totalPaise,
      printed: printed.error === null,
    }).catch(() => ({ error: "No internet. The reprint was not logged." }));
    setReprinting(null);
    const problem = printed.error ?? logged.error;
    setPrintStatus(
      problem
        ? { status: "error", message: problem }
        : {
            status: "success",
            message: `Bill ${bill.billNo} sent to the printer.`,
          },
    );
  }
  const [isPrinting, setPrinting] = useState(false);
  const [refundTarget, setRefundTarget] = useState<BulkBillRow | null>(null);
  const [kotTarget, setKotTarget] = useState<{
    billId: string;
    billNo: string;
    slips: KotSlip[];
  } | null>(null);

  const allowDelete = canPerformBillAction(role, "delete");
  const allowRefund = canPerformBillAction(role, "refund");

  async function openKot(bill: BulkBillRow) {
    setMessage(null);
    if (!printsKot(bill)) {
      setMessage(
        `${bill.billNo} is Bill alone — no kitchen slip for this order type.`,
      );
      return;
    }
    const loaded = await listKots(bill.billId);
    if (loaded.error) {
      setMessage(loaded.error);
      return;
    }
    if (loaded.slips.length === 0) {
      setMessage(`No kitchen tickets found for ${bill.billNo}.`);
      return;
    }
    setKotTarget({
      billId: bill.billId,
      billNo: bill.billNo,
      slips: loaded.slips,
    });
  }

  return (
    <VStack gap={3}>
      <Text>
        This is one document of the settled bills in the range. Print it, or
        save it as a single PDF from the browser print dialog. Edit, return,
        delete, refund, and KOT reprint are recorded against each bill.
      </Text>
      <SectionCard title="Date range">
        <DateField label="From" value={from} onChange={setFrom} isRequired />
        <DateField label="To" value={to} onChange={setTo} isRequired />
        <Button
          label="Load bills"
          onClick={() => {
            void loadBulkBills({
              from,
              to,
              terminalId: null,
              staffId: null,
            }).then((result) => {
              if ("bills" in result && result.bills) {
                setPack(result.bills);
                setMessage(
                  result.bills.totalCount > result.bills.shown
                    ? `Showing the first ${result.bills.shown} of ${result.bills.totalCount} bills.`
                    : null,
                );
                return;
              }
              setMessage("error" in result ? (result.error ?? null) : null);
            });
          }}
        />
        <Button
          label="Print or save PDF"
          variant="secondary"
          isDisabled={!pack}
          onClick={() => {
            setPrinting(true);
            window.setTimeout(() => {
              window.print();
              setPrinting(false);
            }, 50);
          }}
        />
      </SectionCard>
      {message ? <Text>{message}</Text> : null}
      {printStatus ? (
        <Banner
          status={printStatus.status}
          title={printStatus.message}
          collapsible={false}
        />
      ) : null}
      {pack ? (
        <VStack gap={3} className={isPrinting ? "bulk-print" : undefined}>
          <Heading level={2}>{pack.restaurantName}</Heading>
          {/* Empty profile fields are left out, as on the printed bill. */}
          {pack.address ? <Text>{pack.address}</Text> : null}
          {pack.phone ? <Text>Ph {pack.phone}</Text> : null}
          {pack.gstin ? <Text>GSTIN {pack.gstin}</Text> : null}
          {pack.fssai ? <Text>FSSAI {pack.fssai}</Text> : null}
          {pack.bills.map((bill) => (
            <VStack key={bill.billId} gap={2}>
              <Heading level={3}>
                {bill.billNo} {bill.businessDate} {bill.orderType}
                {bill.tableName ? ` (${bill.tableName})` : ""}
              </Heading>
              {bill.lines.map((line, index) => (
                <Text key={`${bill.billNo}-${index}`}>
                  {line.qty} {line.name} {variantLabel(line.variant)}{" "}
                  {formatPaise(line.amountPaise)}
                </Text>
              ))}
              <Text>Discount {formatPaise(bill.discountPaise)}</Text>
              <Text>Total {formatPaise(bill.totalPaise)}</Text>
              <VStack gap={2} className="bulk-no-print">
                <HStack gap={2} wrap="wrap">
                  <BillControls
                    billId={bill.billId}
                    role={role}
                    actions={
                      allowDelete
                        ? ["edit", "return", "delete"]
                        : ["edit", "return"]
                    }
                  />
                  {allowRefund ? (
                    <Button
                      label="Refund"
                      variant="secondary"
                      onClick={() => setRefundTarget(bill)}
                    />
                  ) : null}
                  <Button
                    label={
                      reprinting === bill.billId ? "Printing…" : "Reprint bill"
                    }
                    variant="secondary"
                    isLoading={reprinting === bill.billId}
                    isDisabled={reprinting !== null}
                    onClick={() => void reprintBill(bill)}
                  />
                  <Button
                    label="Reprint KOT"
                    variant="secondary"
                    onClick={() => void openKot(bill)}
                  />
                  <RevisionHistoryButton
                    billId={bill.billId}
                    billNo={bill.billNo}
                  />
                </HStack>
              </VStack>
            </VStack>
          ))}
        </VStack>
      ) : null}
      {pack && refundTarget && allowRefund ? (
        <AppDialog
          isOpen={refundTarget !== null}
          onOpenChange={(isOpen) => {
            if (!isOpen) {
              setRefundTarget(null);
            }
          }}
          width={480}
          title={`Refund ${refundTarget.billNo}`}
        >
          <VStack gap={2}>
            <RefundForm receipt={toReceipt(pack, refundTarget)} />
          </VStack>
        </AppDialog>
      ) : null}
      {kotTarget
        ? createPortal(
            <VStack className="pos-print-root" gap={2}>
              {kotTarget.slips.map((slip) => (
                <PrintKot key={slip.kotId} slip={slip} isPrinting />
              ))}
            </VStack>,
            document.body,
          )
        : null}
      {kotTarget ? (
        <AppDialog
          isOpen={kotTarget !== null}
          onOpenChange={(isOpen) => {
            if (!isOpen) {
              setKotTarget(null);
            }
          }}
          width={420}
          title={`Kitchen tickets for ${kotTarget.billNo}`}
        >
          <VStack gap={2}>
            {kotTarget.slips.map((slip) => (
              <PrintKot key={slip.kotId} slip={slip} isPrinting={false} />
            ))}
            <Button
              label="Print KOT"
              variant="primary"
              onClick={() => {
                void (async () => {
                  for (const slip of kotTarget.slips) {
                    const printed = await requestPrint({
                      kind: "kot",
                      paper: PRINT_PAPER,
                      billId: kotTarget.billId,
                      text: formatKotSlip(slip, RECEIPT_COLS_80, "REPRINT"),
                    });
                    if (printed.error) {
                      setPrintStatus({
                        status: "error",
                        message: printed.error,
                      });
                      return;
                    }
                  }
                })();
              }}
            />
          </VStack>
        </AppDialog>
      ) : null}
    </VStack>
  );
}
