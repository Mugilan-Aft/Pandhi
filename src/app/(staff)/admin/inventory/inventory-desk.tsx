"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { FileInput } from "@astryxdesign/core/FileInput";
import { Icon } from "@astryxdesign/core/Icon";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useTransition } from "react";

import { SectionCard } from "@/components/staff/section-card";
import {
  adjustStock,
  approveWastage,
  countStockBatch,
  loadInventory,
  produceStock,
  receiveStock,
  recordWastage,
  uploadWastagePhoto,
} from "@/lib/inventory/actions";
import {
  computeCountVariance,
  formatHumanStock,
  pickDefaultWastageReason,
  splitLowStock,
} from "@/lib/inventory/helpers";
import type { InventorySnapshot } from "@/lib/inventory/schema";
import { MENU_IMAGE_MAX_BYTES } from "@/lib/menu/image";
import { formatPaise } from "@/lib/money/format";
import { AppDialog } from "@/components/staff/app-dialog";

const itemTypes: Record<
  InventorySnapshot["items"][number]["itemType"],
  string
> = {
  raw: "Raw",
  semi_finished: "Semi-finished",
  finished: "Finished",
  packaged: "Packaged",
};

const reasons = [
  { value: "spoilage", label: "Spoilage" },
  { value: "spillage", label: "Spillage" },
  { value: "expired", label: "Expired" },
  { value: "staff_meal", label: "Staff meal" },
  { value: "other", label: "Other" },
];

const reasonLabel = Object.fromEntries(
  reasons.map((reason) => [reason.value, reason.label]),
);

type StockActionMode = "receive" | "adjust" | "produce" | null;

export function InventoryDesk({
  snapshot,
  view = "items",
}: {
  snapshot: InventorySnapshot;
  view?: "items" | "count" | "wastage";
}) {
  const tab = view;
  const [data, setData] = useState<InventorySnapshot>(snapshot);
  const [itemId, setItemId] = useState<string | null>(
    snapshot.items[0]?.id ?? null,
  );
  const [activeMode, setActiveMode] = useState<StockActionMode>(null);
  const [purchaseQty, setPurchaseQty] = useState("");
  const [costRupees, setCostRupees] = useState("");
  const [adjustQty, setAdjustQty] = useState("");
  const [reason, setReason] = useState("");
  const [produceQty, setProduceQty] = useState("");
  const [countInputs, setCountInputs] = useState<Record<string, string>>(() =>
    Object.fromEntries(snapshot.items.map((item) => [item.id, item.onHand])),
  );
  const [countNote, setCountNote] = useState("");
  const [wasteQty, setWasteQty] = useState("");
  const [wasteReason, setWasteReason] = useState<string>(() =>
    pickDefaultWastageReason(snapshot),
  );
  const [note, setNote] = useState("");
  const [photo, setPhoto] = useState<File | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  const { lowStock, allItems } = splitLowStock(data.items);
  const selectedItem = data.items.find((item) => item.id === itemId) ?? null;

  const itemOptions = data.items.map((item) => ({
    value: item.id,
    label: `${item.name} (${formatHumanStock(item.onHand, item.baseUnit, item.purchaseUnit, item.conversionFactor)})`,
  }));

  const produceOptions = data.items
    .filter((item) => item.itemType === "semi_finished")
    .map((item) => ({
      value: item.id,
      label: `${item.name} (${formatHumanStock(item.onHand, item.baseUnit, item.purchaseUnit, item.conversionFactor)})`,
    }));

  async function refreshSnapshot() {
    const fresh = await loadInventory();
    if ("snapshot" in fresh) {
      setData(fresh.snapshot);
      setCountInputs(
        Object.fromEntries(
          fresh.snapshot.items.map((item) => [item.id, item.onHand]),
        ),
      );
    }
  }

  function openAction(mode: Exclude<StockActionMode, null>, targetId?: string) {
    setMessage(null);
    if (targetId) {
      setItemId(targetId);
    } else if (mode === "produce") {
      const firstSemi = data.items.find(
        (item) => item.itemType === "semi_finished",
      );
      if (firstSemi) {
        setItemId(firstSemi.id);
      }
    } else if (!itemId && data.items[0]) {
      setItemId(data.items[0].id);
    }
    setActiveMode(mode);
  }

  const allCountRowsValid =
    data.items.length > 0 &&
    data.items.every(
      (item) =>
        computeCountVariance(
          countInputs[item.id] ?? item.onHand,
          item.onHand,
        ) !== null,
    );

  return (
    <VStack gap={4}>
      <Text>
        On-hand quantities, costs, and wastage totals come from the stock
        ledger.
      </Text>
      {message ? <Text>{message}</Text> : null}

      {tab === "items" ? (
        <VStack gap={4}>
          <SectionCard title="Low stock">
            {lowStock.length === 0 ? (
              <Banner
                status="success"
                title="All items are above reorder level."
                collapsible={false}
              />
            ) : (
              <VStack gap={3}>
                <Banner
                  status="warning"
                  title={`${lowStock.length} ${lowStock.length === 1 ? "item" : "items"} under reorder level`}
                  collapsible={false}
                />
                <Table
                  data={lowStock}
                  idKey="id"
                  columns={[
                    { key: "name", header: "Item" },
                    {
                      key: "onHand",
                      header: "On hand",
                      renderCell: (row) =>
                        formatHumanStock(
                          row.onHand,
                          row.baseUnit,
                          row.purchaseUnit,
                          row.conversionFactor,
                        ),
                    },
                    {
                      key: "minLevel",
                      header: "Reorder level",
                      renderCell: (row) =>
                        formatHumanStock(
                          row.minLevel,
                          row.baseUnit,
                          row.purchaseUnit,
                          row.conversionFactor,
                        ),
                    },
                    {
                      key: "id",
                      header: "Restock",
                      renderCell: (row) => (
                        <Button
                          label="Receive stock"
                          variant="primary"
                          size="sm"
                          onClick={() => openAction("receive", row.id)}
                        />
                      ),
                    },
                  ]}
                />
              </VStack>
            )}
          </SectionCard>

          <HStack gap={2} wrap="wrap">
            <Button
              label="Receive stock"
              variant="primary"
              isDisabled={data.items.length === 0 || isPending}
              onClick={() => openAction("receive")}
            />
            <Button
              label="Adjust stock"
              variant="secondary"
              isDisabled={data.items.length === 0 || isPending}
              onClick={() => openAction("adjust")}
            />
            <Button
              label="Produce batch"
              variant="secondary"
              isDisabled={produceOptions.length === 0 || isPending}
              onClick={() => openAction("produce")}
            />
          </HStack>

          <SectionCard title="All items">
            <Table
              data={allItems}
              idKey="id"
              columns={[
                { key: "name", header: "Item" },
                {
                  key: "itemType",
                  header: "Type",
                  renderCell: (row) => itemTypes[row.itemType],
                },
                {
                  key: "onHand",
                  header: "On hand",
                  renderCell: (row) =>
                    formatHumanStock(
                      row.onHand,
                      row.baseUnit,
                      row.purchaseUnit,
                      row.conversionFactor,
                    ),
                },
                {
                  key: "minLevel",
                  header: "Minimum",
                  renderCell: (row) =>
                    formatHumanStock(
                      row.minLevel,
                      row.baseUnit,
                      row.purchaseUnit,
                      row.conversionFactor,
                    ),
                },
                {
                  key: "low",
                  header: "Level",
                  renderCell: (row) => (
                    <Badge
                      label={row.low ? "Low" : "In stock"}
                      variant={row.low ? "warning" : "success"}
                      icon={
                        <Icon
                          icon={row.low ? "warning" : "check"}
                          size="sm"
                          aria-hidden
                        />
                      }
                    />
                  ),
                },
                {
                  key: "purchaseUnit",
                  header: "Purchase unit",
                  renderCell: (row) =>
                    `${row.purchaseUnit} = ${row.conversionFactor} ${row.baseUnit}`,
                },
                {
                  key: "avgCostPaise",
                  header: "Average cost",
                  renderCell: (row) =>
                    `${formatPaise(row.avgCostPaise)} per ${row.purchaseUnit}`,
                },
              ]}
            />
          </SectionCard>
        </VStack>
      ) : null}

      {tab === "count" ? (
        <VStack gap={4}>
          <SectionCard title="Physical count sheet">
            <Text>
              Tab through the Counted column for each item in its unit and
              submit once for all rows.
            </Text>
            {data.items.length === 0 ? (
              <Text>No inventory items yet.</Text>
            ) : (
              <VStack gap={3}>
                <Table
                  data={data.items}
                  idKey="id"
                  columns={[
                    {
                      key: "name",
                      header: "Item",
                      renderCell: (row) => `${row.name} (${row.baseUnit})`,
                    },
                    {
                      key: "onHand",
                      header: "Expected",
                      renderCell: (row) =>
                        formatHumanStock(
                          row.onHand,
                          row.baseUnit,
                          row.purchaseUnit,
                          row.conversionFactor,
                        ),
                    },
                    {
                      key: "id",
                      header: "Counted",
                      renderCell: (row) => (
                        <TextInput
                          label={`Counted ${row.name}`}
                          isLabelHidden
                          value={countInputs[row.id] ?? row.onHand}
                          onChange={(value) =>
                            setCountInputs((current) => ({
                              ...current,
                              [row.id]: value,
                            }))
                          }
                          inputMode="decimal"
                        />
                      ),
                    },
                    {
                      key: "minLevel",
                      header: "Variance",
                      renderCell: (row) => {
                        const res = computeCountVariance(
                          countInputs[row.id] ?? row.onHand,
                          row.onHand,
                        );
                        if (!res) {
                          return "Invalid";
                        }
                        if (res.diff === 0) {
                          return `0 ${row.baseUnit}`;
                        }
                        return `${res.label} ${row.baseUnit}`;
                      },
                    },
                  ]}
                />
                <TextInput
                  label="Count note"
                  value={countNote}
                  onChange={setCountNote}
                  isOptional
                />
                <Button
                  label="Submit count"
                  variant="primary"
                  isDisabled={!allCountRowsValid || isPending}
                  onClick={() =>
                    startTransition(async () => {
                      const entries = data.items.map((item) => ({
                        itemId: item.id,
                        counted: (countInputs[item.id] ?? item.onHand).trim(),
                      }));
                      const result = await countStockBatch({
                        entries,
                        note: countNote,
                      });
                      if (!result.error) {
                        setCountNote("");
                        await refreshSnapshot();
                      }
                      setMessage(
                        result.error ?? result.message ?? "Count recorded.",
                      );
                    })
                  }
                />
              </VStack>
            )}
          </SectionCard>
          <Heading level={2}>Variance</Heading>
          {data.counts.length === 0 ? (
            <Text>No counts yet.</Text>
          ) : (
            <Table
              data={data.counts}
              idKey="id"
              columns={[
                { key: "itemName", header: "Item" },
                {
                  key: "systemQty",
                  header: "Expected",
                  renderCell: (row) => `${row.systemQty} ${row.baseUnit}`,
                },
                {
                  key: "countedQty",
                  header: "Counted",
                  renderCell: (row) => `${row.countedQty} ${row.baseUnit}`,
                },
                {
                  key: "varianceQty",
                  header: "Variance",
                  renderCell: (row) => `${row.varianceQty} ${row.baseUnit}`,
                },
                {
                  key: "note",
                  header: "Note",
                  renderCell: (row) => row.note || "None",
                },
              ]}
            />
          )}
        </VStack>
      ) : null}

      {tab === "wastage" ? (
        <VStack gap={4}>
          <SectionCard title="Record wastage">
            <Text>
              Wastage is recorded with your name, the cost and the reason. Above
              the restaurant limit it waits until an owner or manager approves
              it; they record it at once. Reason defaults to your most frequent
              cause.
            </Text>
            <Selector
              label="Item"
              hasClear
              options={itemOptions}
              value={itemId}
              onChange={setItemId}
            />
            <TextInput
              label={
                selectedItem
                  ? `Quantity (${selectedItem.baseUnit})`
                  : "Quantity"
              }
              value={wasteQty}
              onChange={setWasteQty}
              inputMode="decimal"
            />
            <Selector
              label="Reason"
              options={reasons}
              value={wasteReason}
              onChange={setWasteReason}
            />
            <TextInput
              label={wasteReason === "other" ? "What happened" : "Note"}
              value={note}
              onChange={setNote}
              isOptional={wasteReason !== "other"}
              description={
                wasteReason === "other" ? "Required for Other." : undefined
              }
            />
            <FileInput
              label="Photo"
              value={photo}
              onChange={(file) => setPhoto(file instanceof File ? file : null)}
              accept="image/jpeg,image/png,image/webp"
              maxSize={MENU_IMAGE_MAX_BYTES}
              description="Optional JPEG, PNG, or WebP. 2 MB maximum."
            />
            <Button
              label="Record wastage"
              variant="primary"
              isDisabled={
                !itemId ||
                isPending ||
                (wasteReason === "other" && note.trim().length === 0)
              }
              onClick={() =>
                startTransition(async () => {
                  if (!itemId) {
                    return;
                  }
                  let photoPath = "";
                  if (photo) {
                    const body = new FormData();
                    body.set("photo", photo);
                    const uploaded = await uploadWastagePhoto(body);
                    if (uploaded.error || !uploaded.path) {
                      setMessage(uploaded.error ?? "Photo was not uploaded.");
                      return;
                    }
                    photoPath = uploaded.path;
                  }
                  const result = await recordWastage({
                    itemId,
                    qty: wasteQty,
                    reason: wasteReason,
                    note,
                    photoPath,
                  });
                  if (!result.error) {
                    setWasteQty("");
                    setNote("");
                    setPhoto(null);
                    await refreshSnapshot();
                  }
                  setMessage(
                    result.error ?? result.message ?? "Wastage recorded.",
                  );
                })
              }
            />
          </SectionCard>
          <Heading level={2}>Waiting for approval</Heading>
          {data.pending.length === 0 ? (
            <Text>No wastage is waiting for approval.</Text>
          ) : (
            <Table
              data={data.pending}
              idKey="id"
              columns={[
                { key: "itemName", header: "Item" },
                {
                  key: "qty",
                  header: "Quantity",
                  renderCell: (row) => `${row.qty} ${row.baseUnit}`,
                },
                {
                  key: "reason",
                  header: "Reason",
                  renderCell: (row) => reasonLabel[row.reason] ?? row.reason,
                },
                {
                  key: "costPaise",
                  header: "Estimated cost",
                  renderCell: (row) => formatPaise(row.costPaise),
                },
                {
                  key: "hasPhoto",
                  header: "Photo",
                  renderCell: (row) => (row.hasPhoto ? "Attached" : "None"),
                },
                {
                  key: "note",
                  header: "Note",
                  renderCell: (row) => row.note || "None",
                },
                {
                  key: "id",
                  header: "Decision",
                  renderCell: (row) => (
                    <Button
                      label={`Approve ${row.itemName}`}
                      variant="secondary"
                      size="sm"
                      isDisabled={isPending}
                      onClick={() =>
                        startTransition(async () => {
                          const result = await approveWastage({
                            requestId: row.id,
                          });
                          if (!result.error) {
                            await refreshSnapshot();
                          }
                          setMessage(
                            result.error ??
                              result.message ??
                              "Wastage recorded.",
                          );
                        })
                      }
                    />
                  ),
                },
              ]}
            />
          )}
          <Heading level={2}>By reason</Heading>
          {data.wastageByReason.length === 0 ? (
            <Text>No wastage recorded.</Text>
          ) : (
            <Table
              data={data.wastageByReason}
              idKey="reason"
              columns={[
                {
                  key: "reason",
                  header: "Reason",
                  renderCell: (row) => reasonLabel[row.reason] ?? row.reason,
                },
                { key: "qty", header: "Quantity" },
                {
                  key: "costPaise",
                  header: "Cost",
                  renderCell: (row) => formatPaise(row.costPaise),
                },
              ]}
            />
          )}
        </VStack>
      ) : null}

      <AppDialog
        isOpen={activeMode !== null}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setActiveMode(null);
          }
        }}
        width={420}
        title={
          activeMode === "receive"
            ? "Receive stock"
            : activeMode === "adjust"
              ? "Adjust stock"
              : "Produce batch"
        }
        footer={
          activeMode ? (
            <>
              <Button label="Cancel" onClick={() => setActiveMode(null)} />
              {activeMode === "receive" ? (
                <Button
                  label="Record purchase"
                  variant="primary"
                  isDisabled={!itemId || isPending}
                  onClick={() =>
                    startTransition(async () => {
                      if (!itemId) {
                        return;
                      }
                      const result = await receiveStock({
                        itemId,
                        purchaseQty,
                        costRupees,
                      });
                      if (!result.error) {
                        setPurchaseQty("");
                        setCostRupees("");
                        setActiveMode(null);
                        await refreshSnapshot();
                      }
                      setMessage(
                        result.error ?? result.message ?? "Purchase recorded.",
                      );
                    })
                  }
                />
              ) : activeMode === "adjust" ? (
                <Button
                  label="Record adjustment"
                  variant="primary"
                  isDisabled={!itemId || isPending}
                  onClick={() =>
                    startTransition(async () => {
                      if (!itemId) {
                        return;
                      }
                      const result = await adjustStock({
                        itemId,
                        qty: adjustQty,
                        reason,
                      });
                      if (!result.error) {
                        setAdjustQty("");
                        setReason("");
                        setActiveMode(null);
                        await refreshSnapshot();
                      }
                      setMessage(
                        result.error ??
                          result.message ??
                          "Adjustment recorded.",
                      );
                    })
                  }
                />
              ) : (
                <Button
                  label="Produce batch"
                  variant="primary"
                  isDisabled={!itemId || isPending}
                  onClick={() =>
                    startTransition(async () => {
                      if (!itemId) {
                        return;
                      }
                      const result = await produceStock({
                        itemId,
                        qty: produceQty,
                      });
                      if (!result.error) {
                        setProduceQty("");
                        setActiveMode(null);
                        await refreshSnapshot();
                      }
                      setMessage(
                        result.error ?? result.message ?? "Batch produced.",
                      );
                    })
                  }
                />
              )}
            </>
          ) : null
        }
      >
        {activeMode === "receive" ? (
          <VStack gap={3}>
            <Selector
              label="Item"
              hasClear
              options={itemOptions}
              value={itemId}
              onChange={setItemId}
            />
            <TextInput
              label={
                selectedItem
                  ? `Quantity (${selectedItem.purchaseUnit})`
                  : "Purchase quantity"
              }
              description={
                selectedItem
                  ? `1 ${selectedItem.purchaseUnit} = ${selectedItem.conversionFactor} ${selectedItem.baseUnit}`
                  : "Entered in the purchase unit."
              }
              value={purchaseQty}
              onChange={setPurchaseQty}
              inputMode="decimal"
            />
            <TextInput
              label="Total cost (rupees)"
              value={costRupees}
              onChange={setCostRupees}
              inputMode="decimal"
            />
          </VStack>
        ) : null}

        {activeMode === "adjust" ? (
          <VStack gap={3}>
            <Selector
              label="Item"
              hasClear
              options={itemOptions}
              value={itemId}
              onChange={setItemId}
            />
            <TextInput
              label={
                selectedItem
                  ? `Adjustment (${selectedItem.baseUnit})`
                  : "Quantity"
              }
              description="Use a minus sign to reduce stock."
              value={adjustQty}
              onChange={setAdjustQty}
              inputMode="decimal"
            />
            <TextInput label="Reason" value={reason} onChange={setReason} />
          </VStack>
        ) : null}

        {activeMode === "produce" ? (
          <VStack gap={3}>
            <Selector
              label="Semi-finished item"
              hasClear
              options={produceOptions}
              value={itemId}
              onChange={setItemId}
            />
            <TextInput
              label={
                selectedItem
                  ? `Batch quantity (${selectedItem.baseUnit})`
                  : "Batch quantity"
              }
              value={produceQty}
              onChange={setProduceQty}
              inputMode="decimal"
            />
          </VStack>
        ) : null}
      </AppDialog>
    </VStack>
  );
}
