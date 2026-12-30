"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Collapsible } from "@astryxdesign/core/Collapsible";
import { Grid } from "@astryxdesign/core/Grid";
import { MultiSelector } from "@astryxdesign/core/MultiSelector";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { Thumbnail } from "@astryxdesign/core/Thumbnail";
import Link from "next/link";
import { useEffect, useState, useTransition } from "react";

import {
  cancelEmptyBill,
  clearBillRequest,
  mergeTables,
  moveTable,
  openTable,
  rotateTableQr,
  splitBill,
  transferItems,
} from "@/lib/floor/actions";
import { useFloorLive } from "@/lib/floor/connection";
import {
  buildGroupedTableOptions,
  compareRooms,
  roomTitle,
  toFloorRoom,
  type ServiceMode,
} from "@/lib/floor/admin-schema";
import { BillControls, type BillActorRole } from "@/app/(staff)/bill-controls";
import { AppDialog } from "@/components/staff/app-dialog";
import { SavedFileNotice } from "@/components/staff/saved-file-notice";
import { StatusLegend, StatusPill } from "@/components/staff/status-pill";
import { TableTile } from "@/components/staff/table-tile";
import { addItems } from "@/lib/billing/actions";
import { formatPaise } from "@/lib/money/format";
import { createClient } from "@/lib/db/client";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { visibleTableStatus } from "@/lib/floor/table-status";
import {
  QR_NOT_PUBLIC,
  saveQrPng,
  qrDownloadName,
  tableOrderUrl,
  tableQrPng,
} from "@/lib/floor/table-qr";
import type { SavedFile } from "@/lib/files/save-file";

export type TableStatus = "free" | "occupied" | "bill_requested" | "reserved";

const statusLabel: Record<TableStatus, string> = {
  free: "Free",
  occupied: "Occupied",
  bill_requested: "Bill requested",
  reserved: "Reserved",
};

export type FloorRoom = {
  id: string;
  name: string;
  sortOrder?: number;
  serviceMode: ServiceMode;
};

export type TableReservation = {
  id: string;
  guestName: string;
  phone: string;
  partySize: number;
  reservedFor: string;
  graceMinutes: number;
};

export type FloorTable = {
  id: string;
  floorId: string;
  name: string;
  seats?: number;
  active?: boolean;
  status: TableStatus;
  qrToken: string;
  sortOrder: number;
  reservation?: TableReservation | null;
};

export type FloorVariant = { id: string; label: string };

type OpenBill = {
  id: string;
  billNo: string;
  tableId: string | null;
  totalPaise: number;
};

type BillLine = {
  id: string;
  itemName: string;
  qty: number;
  lineTotalPaise: number;
};

export function FloorMap({
  rooms: initialRooms,
  tables: initialTables,
  variants,
  role,
  onSettleBill,
  onOpenBill,
  restaurantName = "Amudhen",
  showQrDownload = false,
}: {
  rooms: FloorRoom[];
  tables: FloorTable[];
  variants: FloorVariant[];
  role: BillActorRole | "captain" | null;
  onSettleBill?: (bill: {
    id: string;
    billNo: string;
    totalPaise: number;
    tableId: string | null;
  }) => void;
  /** In the POS: show this bill in the register instead of linking to it. */
  onOpenBill?: (bill: {
    id: string;
    billNo: string;
    totalPaise: number;
    tableId: string | null;
  }) => void;
  restaurantName?: string;
  /** Table cards on the Tables page can download their QR. */
  showQrDownload?: boolean;
}) {
  const { tick, isOffline } = useFloorLive();
  const [localTick, setLocalTick] = useState(0);
  const [rooms, setRooms] = useState(initialRooms);
  const [tables, setTables] = useState(initialTables);
  const [floorId, setFloorId] = useState(initialRooms[0]?.id ?? "");
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [bills, setBills] = useState<OpenBill[]>([]);
  const [lines, setLines] = useState<BillLine[]>([]);
  const [lineBillId, setLineBillId] = useState<string | null>(null);
  const [activeBillId, setActiveBillId] = useState<string | null>(null);
  const [variantId, setVariantId] = useState<string | null>(
    variants[0]?.id ?? null,
  );
  const [moveTo, setMoveTo] = useState<string | null>(null);
  const [mergeFrom, setMergeFrom] = useState<string | null>(null);
  const [splitLines, setSplitLines] = useState<string[]>([]);
  const [splitTo, setSplitTo] = useState<string | null>(null);
  const [transferTo, setTransferTo] = useState<string | null>(null);
  const [qrSrc, setQrSrc] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [savedQr, setSavedQr] = useState<SavedFile | null>(null);
  const [isPending, startTransition] = useTransition();

  const selected = tables.find((table) => table.id === selectedId) ?? null;
  const activeBill = bills.find((bill) => bill.id === activeBillId) ?? null;
  const activeFloorId = rooms.some((room) => room.id === floorId)
    ? floorId
    : (rooms[0]?.id ?? "");
  const roomById = new Map(rooms.map((room) => [room.id, room]));
  const roomLabel = (id: string) => {
    const room = roomById.get(id);
    return room ? roomTitle(room) : null;
  };
  const visible = tables
    .filter(
      (table) => table.active !== false && table.floorId === activeFloorId,
    )
    .sort(
      (left, right) =>
        left.sortOrder - right.sortOrder || left.name.localeCompare(right.name),
    );

  useEffect(() => {
    let cancelled = false;
    const db = createClient();

    async function refreshFloor() {
      await db.schema("app").rpc("expire_stale_reservations");
      const [floorsRes, tablesRes, resRes] = await Promise.all([
        db
          .from("floors")
          .select("id, name, sort_order, service_mode")
          .order("sort_order")
          .order("name"),
        db
          .from("dining_tables")
          .select(
            "id, floor_id, name, seats, status, qr_token, sort_order, active",
          )
          .eq("active", true)
          .order("sort_order"),
        db
          .from("reservations")
          .select(
            "id, table_id, guest_name, phone, party_size, reserved_for, grace_minutes",
          )
          .eq("status", "active"),
      ]);
      if (cancelled || !tablesRes.data) {
        return;
      }
      if (floorsRes.data) {
        setRooms(floorsRes.data.map(toFloorRoom).sort(compareRooms));
      }
      const resByTable = new Map<string, TableReservation>();
      for (const row of resRes.data ?? []) {
        resByTable.set(row.table_id, {
          id: row.id,
          guestName: row.guest_name,
          phone: row.phone,
          partySize: row.party_size,
          reservedFor: row.reserved_for,
          graceMinutes: row.grace_minutes,
        });
      }
      setTables(
        tablesRes.data.flatMap((row) =>
          row.floor_id
            ? [
                {
                  id: row.id,
                  floorId: row.floor_id,
                  name: row.name,
                  seats: row.seats,
                  active: row.active,
                  status: visibleTableStatus(row.status),
                  qrToken: row.qr_token,
                  sortOrder: row.sort_order,
                  reservation: resByTable.get(row.id) ?? null,
                },
              ]
            : [],
        ),
      );
    }

    void refreshFloor();
    const timer = window.setInterval(() => {
      void refreshFloor();
    }, 30_000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [tick, localTick]);

  useEffect(() => {
    if (!selected) {
      return;
    }
    let cancelled = false;
    const db = createClient();
    void db
      .from("bills")
      .select("id, bill_no, table_id, total_paise, status")
      .eq("status", "open")
      .then(({ data }) => {
        if (cancelled || !data) {
          return;
        }
        const open = data.map((row) => ({
          id: row.id,
          billNo: row.bill_no,
          tableId: row.table_id,
          totalPaise: row.total_paise,
        }));
        setBills(open);
        const onTable = open.filter((bill) => bill.tableId === selected.id);
        setActiveBillId((current) =>
          onTable.some((bill) => bill.id === current)
            ? current
            : (onTable[0]?.id ?? null),
        );
      });
    return () => {
      cancelled = true;
    };
  }, [selected, tick, localTick]);

  useEffect(() => {
    if (!activeBillId) {
      return;
    }
    const billId = activeBillId;
    let cancelled = false;
    const db = createClient();
    void db
      .from("bill_lines")
      .select("id, item_name, qty, line_total_paise, kind, sort_order")
      .eq("bill_id", billId)
      .eq("kind", "item")
      .order("sort_order")
      .then(({ data }) => {
        if (cancelled || !data) {
          return;
        }
        setLineBillId(billId);
        setLines(
          data.map((row) => ({
            id: row.id,
            itemName: row.item_name,
            qty: row.qty,
            lineTotalPaise: row.line_total_paise,
          })),
        );
      });
    return () => {
      cancelled = true;
    };
  }, [activeBillId, tick, localTick]);

  useEffect(() => {
    if (!selected) {
      return;
    }
    let cancelled = false;
    const link = tableOrderUrl(selected.qrToken, window.location.origin);
    void tableQrPng(link.url).then((src) => {
      if (!cancelled) {
        setQrSrc(src);
      }
    });
    return () => {
      cancelled = true;
    };
  }, [selected]);

  const run = (task: () => Promise<{ error: string | null }>) => {
    if (isOffline || (typeof navigator !== "undefined" && !navigator.onLine)) {
      setMessage(
        "No internet. Table changes cannot be saved until you are back online.",
      );
      return;
    }
    setMessage(null);
    startTransition(async () => {
      try {
        const result = await task();
        setMessage(result.error);
        if (!result.error) {
          setLocalTick((current) => current + 1);
        }
      } catch {
        setMessage(
          "No internet. Table changes cannot be saved until you are back online.",
        );
      }
    });
  };

  const itemLines = lineBillId === activeBillId ? lines : [];
  const linesLoaded = !activeBill || lineBillId === activeBill.id;
  const totalItemCount = itemLines.reduce((sum, line) => sum + line.qty, 0);
  const itemWord = totalItemCount === 1 ? "item" : "items";
  const canFreeFloor =
    role === "owner" ||
    role === "manager" ||
    role === "cashier" ||
    role === "captain";
  const canSettle =
    role === "owner" || role === "manager" || role === "cashier";
  const billControlRole: BillActorRole | null = canSettle ? role : null;
  const otherBills = bills.filter(
    (bill) => bill.tableId !== selected?.id && bill.id !== activeBill?.id,
  );
  const destinations = tables.filter(
    (table) =>
      table.active !== false &&
      table.id !== selected?.id &&
      (table.status === "free" || table.status === "reserved"),
  );
  const destinationOptions = buildGroupedTableOptions(
    rooms,
    destinations,
    (table, room) =>
      `${table.name} · ${room.name}, ${statusLabel[table.status]}`,
  );
  return (
    <VStack gap={4}>
      <Text type="supporting">Click a table to open its bill.</Text>
      {selected ? null : <SavedFileNotice saved={savedQr} />}
      <HStack gap={4} wrap="wrap" aria-label="Table status legend">
        <StatusLegend status="free" />
        <StatusLegend status="occupied" />
        <StatusLegend status="bill_requested" />
      </HStack>
      {rooms.length > 1 ? (
        <ChoiceButtons
          label="Room"
          value={activeFloorId}
          onChange={setFloorId}
          options={[
            ...rooms.map((room) => ({
              value: room.id,
              label: roomTitle(room),
            })),
          ]}
        />
      ) : (
        <Heading level={2}>
          {rooms[0] ? roomTitle(rooms[0]) : "No floor yet"}
        </Heading>
      )}
      {rooms.length > 0 && visible.length === 0 ? (
        <Text type="supporting">No tables in this room.</Text>
      ) : null}
      <Grid columns={{ minWidth: 160, max: 4 }} gap={3}>
        {visible.map((table) => (
          <VStack key={table.id} gap={2}>
            <TableTile
              name={table.name}
              floorName={roomLabel(table.floorId)}
              seats={table.seats}
              status={table.status}
              isSelected={selected?.id === table.id}
              onSelect={() => {
                setSelectedId(table.id);
                setMessage(null);
                setSavedQr(null);
                setSplitLines([]);
              }}
            />
            {showQrDownload && table.qrToken ? (
              <Button
                label={`Download QR ${table.name}`}
                size="sm"
                variant="secondary"
                onClick={() => {
                  const link = tableOrderUrl(
                    table.qrToken,
                    window.location.origin,
                  );
                  if (!link.forPrint && process.env.NODE_ENV === "production") {
                    setSavedQr({ error: QR_NOT_PUBLIC, message: null });
                    return;
                  }
                  void tableQrPng(link.url)
                    .then((src) =>
                      saveQrPng(
                        src,
                        qrDownloadName(
                          restaurantName,
                          table.name,
                          roomLabel(table.floorId),
                        ),
                      ),
                    )
                    .then(setSavedQr);
                }}
              />
            ) : null}
          </VStack>
        ))}
      </Grid>
      <AppDialog
        isOpen={selected !== null}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setSelectedId(null);
          }
        }}
        width={560}
        bodyLabel="Table actions"
        title={
          selected ? (
            <HStack as="span" gap={2} vAlign="center">
              {selected.name}
              <StatusPill status={selected.status} />
            </HStack>
          ) : (
            "Table"
          )
        }
        subtitle={
          selected
            ? [
                roomLabel(selected.floorId),
                selected.seats ? `${selected.seats} seats` : null,
              ]
                .filter(Boolean)
                .join(" · ")
            : null
        }
        footerStart={
          selected &&
          activeBill &&
          linesLoaded &&
          totalItemCount === 0 &&
          canFreeFloor ? (
            <Button
              label="Cancel empty bill"
              variant="destructive"
              isDisabled={isPending || isOffline}
              onClick={() => run(() => cancelEmptyBill(activeBill.id))}
            />
          ) : null
        }
      >
        {selected ? (
          <VStack gap={4}>
            {message ? (
              <Banner status="error" title={message} collapsible={false} />
            ) : null}
            <SavedFileNotice saved={savedQr} />
            {activeBill ? (
              <Text>
                {[
                  `Bill ${activeBill.billNo}`,
                  linesLoaded ? `${totalItemCount} ${itemWord}` : null,
                  formatPaise(activeBill.totalPaise),
                ]
                  .filter(Boolean)
                  .join(" · ")}
              </Text>
            ) : (
              <Text type="supporting">No open bill on this table.</Text>
            )}
            {activeBill ? (
              <VStack gap={3}>
                {bills.filter((bill) => bill.tableId === selected.id).length >
                1 ? (
                  <Selector
                    label="Bill"
                    options={bills
                      .filter((bill) => bill.tableId === selected.id)
                      .map((bill) => ({
                        value: bill.id,
                        label: `${bill.billNo}, ${formatPaise(bill.totalPaise)}`,
                      }))}
                    value={activeBill.id}
                    onChange={(value) => {
                      if (value) {
                        setActiveBillId(value);
                      }
                    }}
                  />
                ) : null}
                <HStack gap={2} wrap="wrap">
                  {canSettle && onOpenBill ? (
                    <Button
                      label="Open in POS"
                      variant="primary"
                      isDisabled={isPending}
                      onClick={() => {
                        setSelectedId(null);
                        onOpenBill(activeBill);
                      }}
                    />
                  ) : canSettle ? (
                    <Button
                      label="Open in POS"
                      variant="primary"
                      as={Link}
                      href={`/pos?openBill=${encodeURIComponent(activeBill.id)}`}
                      onClick={(event) => {
                        event.currentTarget.closest("dialog")?.close();
                        setSelectedId(null);
                      }}
                    />
                  ) : null}
                  {linesLoaded && totalItemCount > 0 && canSettle ? (
                    onSettleBill ? (
                      <Button
                        label="Settle and free"
                        isDisabled={isPending || isOffline}
                        onClick={() => {
                          setSelectedId(null);
                          onSettleBill(activeBill);
                        }}
                      />
                    ) : (
                      <Button
                        label="Settle in POS"
                        as={Link}
                        href={`/pos?settleBill=${encodeURIComponent(activeBill.id)}`}
                        onClick={(event) => {
                          event.currentTarget.closest("dialog")?.close();
                          setSelectedId(null);
                        }}
                      />
                    )
                  ) : null}
                  {selected.status === "bill_requested" && canFreeFloor ? (
                    <Button
                      label="Clear bill request"
                      isDisabled={isPending}
                      onClick={() => run(() => clearBillRequest(selected.id))}
                    />
                  ) : null}
                </HStack>
                {linesLoaded && totalItemCount > 0 && !canSettle ? (
                  <Text type="supporting">
                    A cashier settles this bill before the table is free.
                  </Text>
                ) : null}
                <HStack gap={2} vAlign="end">
                  <StackItem size="fill">
                    <Selector
                      label="Add item"
                      options={variants.map((item) => ({
                        value: item.id,
                        label: item.label,
                      }))}
                      value={variantId ?? undefined}
                      onChange={(value) => setVariantId(value)}
                    />
                  </StackItem>
                  <Button
                    label="Add"
                    isDisabled={isPending || !variantId}
                    onClick={() => {
                      if (!variantId) {
                        return;
                      }
                      run(async () => {
                        const result = await addItems({
                          billId: activeBill.id,
                          lines: [{ variantId, addonIds: [], qty: 1 }],
                        });
                        return { error: result.error };
                      });
                    }}
                  />
                </HStack>
                <HStack gap={2} vAlign="end">
                  <StackItem size="fill">
                    <Selector
                      label="Move to"
                      hasClear
                      options={destinationOptions}
                      value={moveTo}
                      onChange={setMoveTo}
                    />
                  </StackItem>
                  <Button
                    label="Move"
                    isDisabled={isPending || !moveTo}
                    onClick={() => {
                      if (!moveTo) {
                        return;
                      }
                      run(() => moveTable(activeBill.id, moveTo));
                    }}
                  />
                </HStack>
              </VStack>
            ) : (
              <HStack gap={2}>
                <Button
                  label="Open bill"
                  variant="primary"
                  isDisabled={isPending || isOffline}
                  onClick={() =>
                    run(async () => {
                      const result = await openTable(selected.id);
                      return { error: result.error };
                    })
                  }
                />
              </HStack>
            )}
            <Collapsible
              trigger={<Text weight="medium">More actions</Text>}
              defaultIsOpen={false}
            >
              <VStack gap={3}>
                {activeBill ? (
                  <>
                    <HStack gap={2} vAlign="end">
                      <StackItem size="fill">
                        <Selector
                          label="Merge from"
                          hasClear
                          options={otherBills.map((bill) => ({
                            value: bill.id,
                            label: bill.billNo,
                          }))}
                          value={mergeFrom}
                          onChange={setMergeFrom}
                        />
                      </StackItem>
                      <Button
                        label="Merge tables"
                        isDisabled={isPending || !mergeFrom}
                        onClick={() => {
                          if (!mergeFrom) {
                            return;
                          }
                          run(() => mergeTables(activeBill.id, mergeFrom));
                        }}
                      />
                    </HStack>
                    <MultiSelector
                      label="Items to split or transfer"
                      options={itemLines.map((line) => ({
                        value: line.id,
                        label: `${line.qty} ${line.itemName}`,
                      }))}
                      value={splitLines}
                      onChange={setSplitLines}
                    />
                    <HStack gap={2} vAlign="end">
                      <StackItem size="fill">
                        <Selector
                          label="Split onto"
                          hasClear
                          options={[
                            {
                              value: selected.id,
                              label: `${selected.name} · ${roomById.get(selected.floorId)?.name ?? "Floor"}, this table`,
                            },
                            ...buildGroupedTableOptions(
                              rooms,
                              destinations,
                              (table, room) => `${table.name} · ${room.name}`,
                            ),
                          ]}
                          value={splitTo}
                          onChange={setSplitTo}
                        />
                      </StackItem>
                      <Button
                        label="Split bill"
                        isDisabled={
                          isPending || splitLines.length === 0 || !splitTo
                        }
                        onClick={() => {
                          if (!splitTo) {
                            return;
                          }
                          run(() =>
                            splitBill(activeBill.id, splitLines, splitTo),
                          );
                        }}
                      />
                    </HStack>
                    <HStack gap={2} vAlign="end">
                      <StackItem size="fill">
                        <Selector
                          label="Transfer to bill"
                          hasClear
                          options={otherBills.map((bill) => ({
                            value: bill.id,
                            label: bill.billNo,
                          }))}
                          value={transferTo}
                          onChange={setTransferTo}
                        />
                      </StackItem>
                      <Button
                        label="Transfer items"
                        isDisabled={
                          isPending || splitLines.length === 0 || !transferTo
                        }
                        onClick={() => {
                          if (!transferTo) {
                            return;
                          }
                          run(() =>
                            transferItems(
                              activeBill.id,
                              transferTo,
                              splitLines,
                            ),
                          );
                        }}
                      />
                    </HStack>
                    {billControlRole ? (
                      <BillControls
                        billId={activeBill.id}
                        role={billControlRole}
                        actions={["edit", "delete"]}
                      />
                    ) : null}
                  </>
                ) : null}
                <HStack gap={3} vAlign="center" wrap="wrap">
                  {qrSrc ? (
                    <Thumbnail
                      src={qrSrc}
                      alt={`QR code for ${selected.name}`}
                      label={`${selected.name} QR`}
                    />
                  ) : null}
                  <VStack gap={1}>
                    <Text type="supporting">QR token {selected.qrToken}</Text>
                    <Text type="supporting">
                      Rotating it stops the old printed QR.
                    </Text>
                  </VStack>
                  <Button
                    label="Download QR"
                    isDisabled={!qrSrc}
                    onClick={() => {
                      if (!qrSrc || !selected) {
                        return;
                      }
                      if (
                        !tableOrderUrl(selected.qrToken, window.location.origin)
                          .forPrint
                      ) {
                        setSavedQr({ error: QR_NOT_PUBLIC, message: null });
                        return;
                      }
                      void saveQrPng(
                        qrSrc,
                        qrDownloadName(
                          restaurantName,
                          selected.name,
                          roomLabel(selected.floorId),
                        ),
                      ).then(setSavedQr);
                    }}
                  />
                  <Button
                    label="Rotate QR"
                    isDisabled={isPending}
                    onClick={() =>
                      run(async () => {
                        const result = await rotateTableQr(selected.id);
                        return { error: result.error };
                      })
                    }
                  />
                </HStack>
              </VStack>
            </Collapsible>
          </VStack>
        ) : null}
      </AppDialog>
    </VStack>
  );
}
