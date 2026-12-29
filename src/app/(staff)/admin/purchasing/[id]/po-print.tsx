"use client";

import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Heading, Text } from "@astryxdesign/core/Text";
import { useSyncExternalStore } from "react";
import { createPortal } from "react-dom";

import {
  paymentTermsLabel,
  purchaseOrderStatusLabel,
  type PurchaseOrderDocument,
} from "@/lib/purchasing/schema";
import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";

import "../print.css";

function subscribeToPrint() {
  return () => {};
}

function PoSheet({ document }: { document: PurchaseOrderDocument }) {
  return (
    <VStack gap={2}>
      <Heading level={2}>{document.restaurantName}</Heading>
      {document.legalName ? <Text>{document.legalName}</Text> : null}
      {document.address ? <Text>{document.address}</Text> : null}
      <Text>GSTIN {document.gstin || "Not set"}</Text>
      <Text>Purchase order {document.poNo}</Text>
      <Text>Status {purchaseOrderStatusLabel[document.status]}</Text>
      <Text>Date {document.orderedOn}</Text>
      <Text>Vendor {document.vendorName}</Text>
      <Text>Vendor GSTIN {document.vendorGstin || "Not set"}</Text>
      <Text>Payment terms {paymentTermsLabel(document.paymentTermsDays)}</Text>
      {document.contactName ? (
        <Text>
          Contact {document.contactName}
          {document.phone ? `, ${document.phone}` : ""}
          {document.email ? `, ${document.email}` : ""}
        </Text>
      ) : null}
      {document.lines.map((line) => (
        <Text key={line.lineId}>
          {line.qty} {line.purchaseUnit} {line.itemName}.{" "}
          {formatPaise(line.unitCostPaise)} each.{" "}
          {formatPaise(line.lineTotalPaise)}
        </Text>
      ))}
      <Text>Total {formatPaise(document.totalPaise)}</Text>
      {document.notes ? <Text>Note {document.notes}</Text> : null}
    </VStack>
  );
}

export function PoPrint({ document }: { document: PurchaseOrderDocument }) {
  const isReady = useSyncExternalStore(
    subscribeToPrint,
    () => true,
    () => false,
  );

  return (
    <VStack gap={4}>
      <Heading level={2}>Purchase order {document.poNo}</Heading>
      <SectionCard title="Purchase order">
        <Text>Status {purchaseOrderStatusLabel[document.status]}</Text>
        <Button
          label="Purchasing"
          href="/admin/purchasing"
          variant="secondary"
        />
        <Button
          label="Print or save PDF"
          variant="primary"
          onClick={() => window.print()}
        />
        <PoSheet document={document} />
        <Table
          data={document.lines}
          idKey="lineId"
          columns={[
            { key: "itemName", header: "Item" },
            {
              key: "qty",
              header: "Quantity",
              renderCell: (row) => `${row.qty} ${row.purchaseUnit}`,
            },
            {
              key: "unitCostPaise",
              header: "Unit cost",
              renderCell: (row) => formatPaise(row.unitCostPaise),
            },
            {
              key: "lineTotalPaise",
              header: "Line total",
              renderCell: (row) => formatPaise(row.lineTotalPaise),
            },
          ]}
        />
      </SectionCard>
      {isReady
        ? createPortal(
            <VStack className="po-print-root" gap={2}>
              <PoSheet document={document} />
            </VStack>,
            window.document.body,
          )
        : null}
    </VStack>
  );
}
