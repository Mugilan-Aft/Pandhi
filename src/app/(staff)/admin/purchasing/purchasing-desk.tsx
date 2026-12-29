"use client";

import { FormGrid } from "@/components/staff/form-grid";
import { SectionCard } from "@/components/staff/section-card";
import { displayDate } from "@/lib/reports/date-range";

import { Button } from "@astryxdesign/core/Button";
import { Selector } from "@astryxdesign/core/Selector";
import { VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useTransition } from "react";

import {
  closePurchaseOrder,
  postGoodsReceipt,
  returnPurchase,
  savePurchaseOrder,
  saveVendor,
  sendPurchaseOrder,
} from "@/lib/purchasing/actions";
import {
  paymentTermsLabel,
  priceKindLabel,
  purchaseOrderStatusLabel,
  type PurchasingSnapshot,
} from "@/lib/purchasing/schema";
import { formatPaise, paiseInput } from "@/lib/money/format";
import { rupeesToPaise } from "@/lib/money/rupees";
import { ChoiceButtons } from "@/components/staff/choice-buttons";

const terms = [
  { value: "0", label: "Due on receipt" },
  { value: "7", label: "Net 7" },
  { value: "15", label: "Net 15" },
  { value: "30", label: "Net 30" },
];

function outcome(result: { error?: string; message?: string }) {
  return result.error ?? result.message ?? null;
}

type DraftLine = {
  itemId: string;
  itemName: string;
  purchaseUnit: string;
  qty: string;
  costRupees: string;
};

export function PurchasingDesk({ snapshot }: { snapshot: PurchasingSnapshot }) {
  const [tab, setTab] = useState("vendors");
  const [vendorId, setVendorId] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [gstin, setGstin] = useState("");
  const [termsDays, setTermsDays] = useState("7");
  const [contactName, setContactName] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [orderVendorId, setOrderVendorId] = useState<string | null>(null);
  const [orderId, setOrderId] = useState<string | null>(null);
  const [itemId, setItemId] = useState<string | null>(null);
  const [qty, setQty] = useState("");
  const [costRupees, setCostRupees] = useState("");
  const [draftLines, setDraftLines] = useState<DraftLine[]>([]);
  const [orderKey, setOrderKey] = useState(() => crypto.randomUUID());
  const [openOrderId, setOpenOrderId] = useState<string | null>(null);
  const [receiptLineId, setReceiptLineId] = useState<string | null>(null);
  const [receiptQty, setReceiptQty] = useState("");
  const [receiptCost, setReceiptCost] = useState("");
  const [receiptKey, setReceiptKey] = useState(() => crypto.randomUUID());
  const [returnLineId, setReturnLineId] = useState<string | null>(null);
  const [returnQty, setReturnQty] = useState("");
  const [returnReason, setReturnReason] = useState("");
  const [returnKey, setReturnKey] = useState(() => crypto.randomUUID());
  const [historyVendorId, setHistoryVendorId] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  const activeVendors = snapshot.vendors.filter((vendor) => vendor.active);
  const vendorOptions = activeVendors.map((vendor) => ({
    value: vendor.id,
    label: vendor.name,
  }));
  const itemOptions = snapshot.items.map((item) => ({
    value: item.id,
    label: `${item.name} (${item.purchaseUnit})`,
  }));
  const orderOptions = snapshot.orders.map((order) => ({
    value: order.id,
    label: `${order.poNo} ${purchaseOrderStatusLabel[order.status]}`,
  }));
  const openOrders = snapshot.orders.filter(
    (order) => order.status === "sent" || order.status === "partially_received",
  );
  const openOrderOptions = openOrders.map((order) => ({
    value: order.id,
    label: order.poNo,
  }));
  const selectedOrder =
    snapshot.orders.find((order) => order.id === orderId) ?? null;
  const receiptChoices = snapshot.openLines.filter(
    (line) => !openOrderId || line.orderId === openOrderId,
  );
  const receiptOptions = receiptChoices.map((line) => ({
    value: line.lineId,
    label: `${line.poNo} ${line.itemName} (${line.remainingQty} ${line.purchaseUnit} left)`,
  }));
  const returnOptions = snapshot.returnLines.map((line) => ({
    value: line.lineId,
    label: `${line.grnNo} ${line.itemName} (${line.remainingQty} ${line.purchaseUnit} left)`,
  }));
  const historyRows = historyVendorId
    ? snapshot.history.filter((row) => row.vendorId === historyVendorId)
    : snapshot.history;

  function chooseVendor(next: string | null) {
    setVendorId(next);
    const vendor = snapshot.vendors.find((item) => item.id === next);
    if (!vendor) {
      setName("");
      setGstin("");
      setTermsDays("7");
      setContactName("");
      setPhone("");
      setEmail("");
      return;
    }
    setName(vendor.name);
    setGstin(vendor.gstin);
    setTermsDays(String(vendor.paymentTermsDays));
    setContactName(vendor.contactName);
    setPhone(vendor.phone);
    setEmail(vendor.email);
  }

  function addLine() {
    const item = snapshot.items.find((row) => row.id === itemId);
    if (!item || qty.trim() === "" || costRupees.trim() === "") {
      setMessage("Choose an item, a quantity, and a cost.");
      return;
    }
    setDraftLines((current) => {
      const next = current.filter((line) => line.itemId !== item.id);
      return [
        ...next,
        {
          itemId: item.id,
          itemName: item.name,
          purchaseUnit: item.purchaseUnit,
          qty: qty.trim(),
          costRupees: costRupees.trim(),
        },
      ];
    });
    setQty("");
    setCostRupees("");
    setMessage(null);
  }

  function chooseReceiptLine(next: string | null) {
    setReceiptLineId(next);
    const line = snapshot.openLines.find((item) => item.lineId === next);
    if (!line) {
      return;
    }
    setReceiptQty(line.remainingQty);
    setReceiptCost(paiseInput(line.unitCostPaise));
  }

  function chooseReturnLine(next: string | null) {
    setReturnLineId(next);
    const line = snapshot.returnLines.find((item) => item.lineId === next);
    if (line) {
      setReturnQty(line.remainingQty);
    }
  }

  return (
    <VStack gap={4}>
      <Text>
        Vendor prices, order totals, and receipt costs are stored in paise by
        the database.
      </Text>
      {message ? <Text>{message}</Text> : null}
      <ChoiceButtons
        label="Purchasing sections"
        appearance="tabs"
        value={tab}
        onChange={setTab}
        options={[
          { value: "vendors", label: "Vendors" },
          { value: "orders", label: "Orders" },
          { value: "receive", label: "Receive" },
          { value: "returns", label: "Returns" },
          { value: "history", label: "History" },
        ]}
      />
      {tab === "vendors" ? (
        <VStack gap={4}>
          <Table
            data={snapshot.vendors}
            idKey="id"
            columns={[
              { key: "name", header: "Vendor" },
              {
                key: "gstin",
                header: "GSTIN",
                renderCell: (row) => row.gstin || "Not set",
              },
              {
                key: "paymentTermsDays",
                header: "Payment terms",
                renderCell: (row) => paymentTermsLabel(row.paymentTermsDays),
              },
              { key: "contactName", header: "Contact" },
              {
                key: "phone",
                header: "Phone",
                renderCell: (row) => row.phone || "Not set",
              },
              {
                key: "email",
                header: "Email",
                renderCell: (row) => row.email || "Not set",
              },
            ]}
          />
          <SectionCard title="Vendor">
            <FormGrid>
              <Selector
                label="Existing vendor"
                hasClear
                options={snapshot.vendors.map((vendor) => ({
                  value: vendor.id,
                  label: vendor.name,
                }))}
                value={vendorId}
                onChange={chooseVendor}
              />
              <TextInput label="Name" value={name} onChange={setName} />
              <TextInput label="GSTIN" value={gstin} onChange={setGstin} />
              <Selector
                label="Payment terms"
                options={terms}
                value={termsDays}
                onChange={setTermsDays}
              />
              <TextInput
                label="Contact name"
                value={contactName}
                onChange={setContactName}
              />
              <TextInput label="Phone" value={phone} onChange={setPhone} />
              <TextInput label="Email" value={email} onChange={setEmail} />
            </FormGrid>
            <Button
              label={vendorId ? "Save vendor" : "Add vendor"}
              variant="primary"
              isDisabled={isPending}
              onClick={() => {
                startTransition(async () => {
                  const result = await saveVendor({
                    vendorId,
                    name,
                    gstin,
                    paymentTermsDays: termsDays,
                    contactName,
                    phone,
                    email,
                  });
                  setMessage(outcome(result));
                });
              }}
            />
          </SectionCard>
        </VStack>
      ) : null}
      {tab === "orders" ? (
        <VStack gap={4}>
          <Table
            data={snapshot.orders}
            idKey="id"
            columns={[
              { key: "poNo", header: "PO" },
              { key: "vendorName", header: "Vendor" },
              {
                key: "status",
                header: "Status",
                renderCell: (row) => purchaseOrderStatusLabel[row.status],
              },
              {
                key: "totalPaise",
                header: "Total",
                renderCell: (row) => formatPaise(row.totalPaise),
              },
              {
                key: "orderedOn",
                header: "Date",
                renderCell: (row) =>
                  row.orderedOn ? displayDate(row.orderedOn) : "Not sent",
              },
            ]}
          />
          <SectionCard title="Order">
            <Selector
              label="Saved order"
              hasClear
              options={orderOptions}
              value={orderId}
              onChange={setOrderId}
            />
            {selectedOrder ? (
              <Text>
                {selectedOrder.poNo} is{" "}
                {purchaseOrderStatusLabel[selectedOrder.status]}. Total{" "}
                {formatPaise(selectedOrder.totalPaise)}.
              </Text>
            ) : (
              <Text>Select an order to send, close, or print it.</Text>
            )}
            {selectedOrder ? (
              <Button
                label="Print or save PDF"
                href={`/admin/purchasing/${selectedOrder.id}`}
                variant="secondary"
              />
            ) : null}
            {selectedOrder?.status === "draft" ? (
              <Button
                label="Send order"
                variant="primary"
                isDisabled={isPending}
                onClick={() => {
                  startTransition(async () => {
                    const result = await sendPurchaseOrder(selectedOrder.id);
                    setMessage(outcome(result));
                  });
                }}
              />
            ) : null}
            {selectedOrder &&
            (selectedOrder.status === "sent" ||
              selectedOrder.status === "partially_received") ? (
              <Button
                label="Close order"
                variant="secondary"
                isDisabled={isPending}
                onClick={() => {
                  startTransition(async () => {
                    const result = await closePurchaseOrder(selectedOrder.id);
                    setMessage(outcome(result));
                  });
                }}
              />
            ) : null}
          </SectionCard>
          <SectionCard title="Draft lines">
            <Text>The order total is calculated when you save.</Text>
            <FormGrid>
              <Selector
                label="Vendor"
                hasClear
                options={vendorOptions}
                value={orderVendorId}
                onChange={setOrderVendorId}
              />
              <Selector
                label="Item"
                hasClear
                options={itemOptions}
                value={itemId}
                onChange={setItemId}
              />
              <TextInput
                label="Quantity"
                value={qty}
                onChange={setQty}
                inputMode="decimal"
              />
              <TextInput
                label="Unit cost rupees"
                value={costRupees}
                onChange={setCostRupees}
                inputMode="decimal"
              />
            </FormGrid>
            <Button label="Add line" variant="secondary" onClick={addLine} />
            <Table
              data={draftLines}
              idKey="itemId"
              columns={[
                { key: "itemName", header: "Item" },
                {
                  key: "qty",
                  header: "Quantity",
                  renderCell: (row) => `${row.qty} ${row.purchaseUnit}`,
                },
                { key: "costRupees", header: "Unit cost rupees" },
              ]}
            />
            <Button
              label="Clear lines"
              variant="secondary"
              isDisabled={draftLines.length === 0}
              onClick={() => setDraftLines([])}
            />
            <Button
              label={
                selectedOrder?.status === "draft"
                  ? "Save draft changes"
                  : "Save draft"
              }
              variant="primary"
              isDisabled={isPending || orderKey.length === 0}
              onClick={() => {
                if (!orderVendorId) {
                  setMessage("Choose a vendor.");
                  return;
                }
                const lines = draftLines.flatMap((line) => {
                  const unitCostPaise = rupeesToPaise(line.costRupees);
                  if (unitCostPaise === null) {
                    return [];
                  }
                  return [
                    {
                      itemId: line.itemId,
                      qty: line.qty,
                      unitCostPaise,
                    },
                  ];
                });
                if (lines.length !== draftLines.length) {
                  setMessage("Enter a unit cost in rupees for every line.");
                  return;
                }
                const editing =
                  selectedOrder?.status === "draft" ? selectedOrder.id : null;
                startTransition(async () => {
                  const result = await savePurchaseOrder({
                    orderId: editing,
                    vendorId: orderVendorId,
                    clientKey: editing ? crypto.randomUUID() : orderKey,
                    lines,
                  });
                  setMessage(outcome(result));
                  if (!("error" in result)) {
                    setDraftLines([]);
                    setOrderKey(crypto.randomUUID());
                  }
                });
              }}
            />
          </SectionCard>
        </VStack>
      ) : null}
      {tab === "receive" ? (
        <VStack gap={4}>
          <Table
            data={snapshot.openLines}
            idKey="lineId"
            columns={[
              { key: "poNo", header: "PO" },
              { key: "itemName", header: "Item" },
              {
                key: "orderedQty",
                header: "Ordered",
                renderCell: (row) => `${row.orderedQty} ${row.purchaseUnit}`,
              },
              {
                key: "remainingQty",
                header: "Remaining",
                renderCell: (row) => `${row.remainingQty} ${row.purchaseUnit}`,
              },
              {
                key: "unitCostPaise",
                header: "Order cost",
                renderCell: (row) =>
                  `${formatPaise(row.unitCostPaise)} per ${row.purchaseUnit}`,
              },
            ]}
          />
          <SectionCard title="Goods receipt">
            <Text>
              Receiving raises stock and updates the average cost from the
              receipt cost.
            </Text>
            <Selector
              label="Open order"
              hasClear
              options={openOrderOptions}
              value={openOrderId}
              onChange={setOpenOrderId}
            />
            <Button
              label="Receive the remaining quantity"
              variant="primary"
              isDisabled={isPending || !openOrderId || receiptKey.length === 0}
              onClick={() => {
                const lines = snapshot.openLines
                  .filter((line) => line.orderId === openOrderId)
                  .map((line) => ({
                    lineId: line.lineId,
                    qty: line.remainingQty,
                    unitCostPaise: line.unitCostPaise,
                  }));
                if (!openOrderId || lines.length === 0) {
                  setMessage("That order has nothing left to receive.");
                  return;
                }
                startTransition(async () => {
                  const result = await postGoodsReceipt({
                    orderId: openOrderId,
                    clientKey: receiptKey,
                    lines,
                  });
                  setMessage(outcome(result));
                  if (!("error" in result)) {
                    setReceiptKey(crypto.randomUUID());
                  }
                });
              }}
            />
            <FormGrid>
              <Selector
                label="Order line"
                hasClear
                options={receiptOptions}
                value={receiptLineId}
                onChange={chooseReceiptLine}
              />
              <TextInput
                label="Quantity to receive"
                value={receiptQty}
                onChange={setReceiptQty}
                inputMode="decimal"
              />
              <TextInput
                label="Unit cost rupees"
                value={receiptCost}
                onChange={setReceiptCost}
                inputMode="decimal"
              />
            </FormGrid>
            <Button
              label="Post this line"
              variant="secondary"
              isDisabled={isPending || receiptKey.length === 0}
              onClick={() => {
                const line = snapshot.openLines.find(
                  (item) => item.lineId === receiptLineId,
                );
                const unitCostPaise = rupeesToPaise(receiptCost);
                if (!line || unitCostPaise === null) {
                  setMessage("Choose a line, a quantity, and a cost.");
                  return;
                }
                startTransition(async () => {
                  const result = await postGoodsReceipt({
                    orderId: line.orderId,
                    clientKey: receiptKey,
                    lines: [
                      {
                        lineId: line.lineId,
                        qty: receiptQty,
                        unitCostPaise,
                      },
                    ],
                  });
                  setMessage(outcome(result));
                  if (!("error" in result)) {
                    setReceiptKey(crypto.randomUUID());
                  }
                });
              }}
            />
          </SectionCard>
          <Table
            data={snapshot.receipts}
            idKey="id"
            columns={[
              { key: "grnNo", header: "GRN" },
              { key: "poNo", header: "PO" },
              { key: "vendorName", header: "Vendor" },
              {
                key: "totalPaise",
                header: "Total",
                renderCell: (row) => formatPaise(row.totalPaise),
              },
            ]}
          />
        </VStack>
      ) : null}
      {tab === "returns" ? (
        <VStack gap={4}>
          <Table
            data={snapshot.returns}
            idKey="id"
            columns={[
              { key: "grnNo", header: "GRN" },
              { key: "itemName", header: "Item" },
              { key: "qty", header: "Quantity" },
              {
                key: "costPaise",
                header: "Cost",
                renderCell: (row) => formatPaise(row.costPaise),
              },
              { key: "reason", header: "Reason" },
            ]}
          />
          <SectionCard title="Return to vendor">
            <FormGrid>
              <Selector
                label="Receipt line"
                hasClear
                options={returnOptions}
                value={returnLineId}
                onChange={chooseReturnLine}
              />
              <TextInput
                label="Quantity"
                value={returnQty}
                onChange={setReturnQty}
                inputMode="decimal"
              />
              <TextInput
                label="Reason"
                value={returnReason}
                onChange={setReturnReason}
              />
            </FormGrid>
            <Button
              label="Record return"
              variant="primary"
              isDisabled={isPending || returnKey.length === 0}
              onClick={() => {
                if (!returnLineId) {
                  setMessage("Choose a receipt line.");
                  return;
                }
                startTransition(async () => {
                  const result = await returnPurchase({
                    lineId: returnLineId,
                    qty: returnQty,
                    reason: returnReason,
                    clientKey: returnKey,
                  });
                  setMessage(outcome(result));
                  if (!("error" in result)) {
                    setReturnKey(crypto.randomUUID());
                    setReturnReason("");
                  }
                });
              }}
            />
          </SectionCard>
        </VStack>
      ) : null}
      {tab === "history" ? (
        <VStack gap={4}>
          <Selector
            label="Vendor"
            hasClear
            options={snapshot.vendors.map((vendor) => ({
              value: vendor.id,
              label: vendor.name,
            }))}
            value={historyVendorId}
            onChange={setHistoryVendorId}
          />
          <Table
            data={historyRows}
            idKey="id"
            columns={[
              {
                key: "recordedOn",
                header: "Date",
                renderCell: (row) => displayDate(row.recordedOn),
              },
              { key: "vendorName", header: "Vendor" },
              { key: "itemName", header: "Item" },
              {
                key: "kind",
                header: "Kind",
                renderCell: (row) => priceKindLabel[row.kind],
              },
              {
                key: "qty",
                header: "Quantity",
              },
              {
                key: "unitCostPaise",
                header: "Unit cost",
                renderCell: (row) => formatPaise(row.unitCostPaise),
              },
            ]}
          />
        </VStack>
      ) : null}
    </VStack>
  );
}
