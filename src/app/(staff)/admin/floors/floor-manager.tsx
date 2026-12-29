"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Grid } from "@astryxdesign/core/Grid";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Switch } from "@astryxdesign/core/Switch";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { Thumbnail } from "@astryxdesign/core/Thumbnail";
import { useRouter } from "next/navigation";
import { useEffect, useState, useTransition } from "react";

import type { TableStatus } from "@/app/(staff)/floor-map";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { SectionCard } from "@/components/staff/section-card";
import { rotateTableQr } from "@/lib/floor/actions";
import {
  createTablesBulk,
  deleteFloor,
  deleteTable,
  reorderFloors,
  saveFloor,
  saveTable,
  setTableActive,
} from "@/lib/floor/admin-actions";
import {
  bulkTableNamesPreview,
  serviceModeLabel,
  roomTitle,
  serviceModes,
  suggestedPrefix,
  type ServiceMode,
} from "@/lib/floor/admin-schema";
import { AppDialog } from "@/components/staff/app-dialog";
import {
  QR_NOT_PUBLIC,
  saveQrPng,
  printQrCard,
  qrDownloadName,
  tableOrderUrl,
  tableQrPng,
} from "@/lib/floor/table-qr";
import type { SavedFile } from "@/lib/files/save-file";
import { SavedFileNotice } from "@/components/staff/saved-file-notice";

export type ManagedFloor = {
  id: string;
  name: string;
  sortOrder: number;
  /** "table" = AC room; "counter" = Non-AC room. */
  serviceMode: ServiceMode;
};

export type ManagedTable = {
  id: string;
  floorId: string;
  name: string;
  seats: number;
  status: TableStatus;
  active: boolean;
  qrToken: string;
  sortOrder: number;
  hasBills: boolean;
};

const statusLabel: Record<TableStatus, string> = {
  free: "Free",
  occupied: "Occupied",
  bill_requested: "Bill requested",
  reserved: "Reserved",
};

function statusDotVariant(
  table: ManagedTable,
): "success" | "warning" | "error" | "neutral" {
  if (!table.active) {
    return "neutral";
  }
  if (table.status === "free") {
    return "success";
  }
  if (table.status === "bill_requested") {
    return "error";
  }
  return "warning";
}

/** AC or Non-AC first, then a room of that type. */
function RoomPicker({
  floors,
  mode,
  floorId,
  onMode,
  onFloor,
  onAddRoom,
}: {
  floors: ManagedFloor[];
  mode: ServiceMode;
  floorId: string;
  onMode: (mode: ServiceMode) => void;
  onFloor: (floorId: string) => void;
  onAddRoom: (mode: ServiceMode) => void;
}) {
  const rooms = floors.filter((floor) => floor.serviceMode === mode);
  const type = serviceModeLabel[mode];
  return (
    <>
      <VStack gap={1}>
        <Text weight="semibold">Room type</Text>
        <ChoiceButtons
          label="Room type"
          isFill
          value={mode}
          onChange={(value) => onMode(value as ServiceMode)}
          options={serviceModes.map((each) => ({
            value: each,
            label: serviceModeLabel[each],
          }))}
        />
      </VStack>
      {rooms.length === 0 ? (
        <HStack gap={2} vAlign="center" wrap="wrap">
          <Text>There is no {type} room yet.</Text>
          <Button
            label={`Add a ${type} room`}
            size="sm"
            variant="secondary"
            onClick={() => onAddRoom(mode)}
          />
        </HStack>
      ) : (
        <Selector
          label="Floor"
          options={rooms.map((floor) => ({
            value: floor.id,
            label: floor.name,
          }))}
          value={floorId || undefined}
          onChange={(value) => {
            if (value) {
              onFloor(value);
            }
          }}
        />
      )}
    </>
  );
}

export function FloorManager({
  restaurantName,
  initialFloors,
  initialTables,
}: {
  restaurantName: string;
  initialFloors: ManagedFloor[];
  initialTables: ManagedTable[];
}) {
  const router = useRouter();
  const [selectedFloorId, setSelectedFloorId] = useState<string>(
    initialFloors[0]?.id ?? "",
  );
  const [showInactive, setShowInactive] = useState(false);
  const [message, setMessage] = useState<{
    status: "success" | "error";
    text: string;
  } | null>(null);
  const [isPending, startTransition] = useTransition();

  // Floor add / rename dialog
  const [floorDialogOpen, setFloorDialogOpen] = useState(false);
  const [editingFloorId, setEditingFloorId] = useState<string | null>(null);
  const [floorName, setFloorName] = useState("");
  const [floorMode, setFloorMode] = useState<ServiceMode>("table");
  const [floorError, setFloorError] = useState<string | null>(null);

  // Table add / edit dialog (rename, change seats, move to another floor)
  const [tableDialogOpen, setTableDialogOpen] = useState(false);
  const [editingTableId, setEditingTableId] = useState<string | null>(null);
  const [tableMode, setTableMode] = useState<ServiceMode>("table");
  const [tableFloorId, setTableFloorId] = useState<string>("");
  const [tableName, setTableName] = useState("");
  const [tableSeats, setTableSeats] = useState("4");
  const [tableError, setTableError] = useState<string | null>(null);

  // Bulk table creation dialog
  const [bulkOpen, setBulkOpen] = useState(false);
  const [bulkMode, setBulkMode] = useState<ServiceMode>("table");
  const [bulkFloorId, setBulkFloorId] = useState<string>("");
  const [bulkPrefix, setBulkPrefix] = useState("AC-");
  const [bulkCount, setBulkCount] = useState("10");
  const [bulkStart, setBulkStart] = useState("1");
  const [bulkSeats, setBulkSeats] = useState("4");
  const [bulkError, setBulkError] = useState<string | null>(null);

  // QR preview dialog
  const [qrTable, setQrTable] = useState<ManagedTable | null>(null);
  const [qrPreview, setQrPreview] = useState<{
    src: string;
    forPrint: boolean;
  } | null>(null);

  const [qrNotice, setQrNotice] = useState<SavedFile | null>(null);

  const floors = initialFloors;
  const activeFloorId = floors.some((floor) => floor.id === selectedFloorId)
    ? selectedFloorId
    : (floors[0]?.id ?? "");
  const activeFloor =
    floors.find((floor) => floor.id === activeFloorId) ?? null;

  const qrFloor = floors.find((floor) => floor.id === qrTable?.floorId);
  const qrRoom = qrFloor ? roomTitle(qrFloor) : "";

  const tablesOnFloor = initialTables.filter(
    (table) =>
      table.floorId === activeFloorId && (showInactive || table.active),
  );

  useEffect(() => {
    let cancelled = false;
    if (!qrTable) {
      return;
    }
    const link = tableOrderUrl(
      qrTable.qrToken,
      typeof window === "undefined" ? undefined : window.location.origin,
    );
    void tableQrPng(link.url).then((dataUrl) => {
      if (!cancelled) {
        setQrPreview({ src: dataUrl, forPrint: link.forPrint });
      }
    });
    return () => {
      cancelled = true;
    };
  }, [qrTable]);

  const qrColumn = {
    key: "qrToken",
    header: "QR link",
    renderCell: (row: ManagedTable) =>
      row.active ? (
        <HStack gap={1} vAlign="center" wrap="wrap">
          <Text type="supporting">/t/{row.qrToken.slice(0, 8)}...</Text>
          <Button
            label={`View QR ${row.name}`}
            size="sm"
            variant="ghost"
            onClick={() => {
              setQrPreview(null);
              setQrTable(row);
            }}
          >
            QR
          </Button>
        </HStack>
      ) : (
        <Text type="supporting">Disabled</Text>
      ),
  } as const;

  /** The room to start with: the one on screen, else the first of its type. */
  function roomFor(mode: ServiceMode): string {
    const rooms = floors.filter((floor) => floor.serviceMode === mode);
    return (
      rooms.find((floor) => floor.id === activeFloorId)?.id ??
      rooms[0]?.id ??
      ""
    );
  }

  function openAddFloor(mode: ServiceMode = "table") {
    setTableDialogOpen(false);
    setBulkOpen(false);
    setEditingFloorId(null);
    setFloorName("");
    setFloorMode(mode);
    setFloorError(null);
    setFloorDialogOpen(true);
  }

  function openRenameFloor(floor: ManagedFloor) {
    setEditingFloorId(floor.id);
    setFloorName(floor.name);
    setFloorMode(floor.serviceMode);
    setFloorError(null);
    setFloorDialogOpen(true);
  }

  function openAddTable() {
    setEditingTableId(null);
    setTableMode(activeFloor?.serviceMode ?? "table");
    setTableFloorId(activeFloorId);
    setTableName("");
    setTableSeats("4");
    setTableError(null);
    setTableDialogOpen(true);
  }

  function openEditTable(table: ManagedTable) {
    setEditingTableId(table.id);
    setTableMode(
      floors.find((floor) => floor.id === table.floorId)?.serviceMode ??
        "table",
    );
    setTableFloorId(table.floorId);
    setTableName(table.name);
    setTableSeats(String(table.seats));
    setTableError(null);
    setTableDialogOpen(true);
  }

  function openBulkDialog() {
    const mode = activeFloor?.serviceMode ?? "table";
    setBulkMode(mode);
    setBulkFloorId(activeFloorId);
    setBulkPrefix(suggestedPrefix(mode));
    setBulkCount("10");
    setBulkStart("1");
    setBulkSeats("4");
    setBulkError(null);
    setBulkOpen(true);
  }

  function handleSaveFloor() {
    setFloorError(null);
    startTransition(async () => {
      const result = await saveFloor({
        id: editingFloorId,
        name: floorName,
        serviceMode: floorMode,
      });
      if (result.error || !result.floor) {
        setFloorError(result.error ?? "Floor could not be saved.");
        return;
      }
      setFloorDialogOpen(false);
      setSelectedFloorId(result.floor.id);
      setMessage({
        status: "success",
        text: editingFloorId
          ? `Renamed floor to ${result.floor.name}.`
          : `Added floor ${result.floor.name}.`,
      });
      router.refresh();
    });
  }

  function handleMoveFloor(index: number, delta: -1 | 1) {
    const swapIndex = index + delta;
    if (swapIndex < 0 || swapIndex >= floors.length) {
      return;
    }
    const nextOrder = floors.map((floor) => floor.id);
    const [moved] = nextOrder.splice(index, 1);
    if (!moved) {
      return;
    }
    nextOrder.splice(swapIndex, 0, moved);
    setMessage(null);
    startTransition(async () => {
      const result = await reorderFloors(nextOrder);
      if (result.error) {
        setMessage({ status: "error", text: result.error });
        return;
      }
      setMessage({ status: "success", text: "Updated floor order." });
      router.refresh();
    });
  }

  function handleDeleteFloor(floor: ManagedFloor) {
    setMessage(null);
    startTransition(async () => {
      const result = await deleteFloor(floor.id);
      if (result.error) {
        setMessage({ status: "error", text: result.error });
        return;
      }
      setMessage({ status: "success", text: `Deleted floor ${floor.name}.` });
      router.refresh();
    });
  }

  function handleSaveTable() {
    setTableError(null);
    startTransition(async () => {
      const result = await saveTable({
        id: editingTableId,
        floorId: tableFloorId,
        name: tableName,
        seats: tableSeats,
      });
      if (result.error || !result.table) {
        setTableError(result.error ?? "Table could not be saved.");
        return;
      }
      setTableDialogOpen(false);
      setSelectedFloorId(tableFloorId);
      const saved = savedTableQr(result.table);
      const room = floors.find((floor) => floor.id === tableFloorId);
      setMessage({
        status: "success",
        text: editingTableId
          ? `Saved ${result.table.name}.`
          : `Added table ${result.table.name}.`,
      });
      if (room && saved) {
        setQrPreview(null);
        setQrTable({
          id: saved.id,
          floorId: tableFloorId,
          name: saved.name,
          seats: Number(tableSeats) || 4,
          status: "free",
          active: true,
          qrToken: saved.qrToken,
          sortOrder: 0,
          hasBills: false,
        });
      }
      router.refresh();
    });
  }

  function handleBulkCreate() {
    setBulkError(null);
    startTransition(async () => {
      const result = await createTablesBulk({
        floorId: bulkFloorId,
        prefix: bulkPrefix,
        count: bulkCount,
        startNumber: bulkStart,
        seats: bulkSeats,
      });
      if (result.error) {
        setBulkError(result.error);
        return;
      }
      setBulkOpen(false);
      setSelectedFloorId(bulkFloorId);
      setMessage({
        status: "success",
        text: `Added ${result.count} tables.`,
      });
      router.refresh();
    });
  }

  function handleToggleTableActive(table: ManagedTable) {
    setMessage(null);
    startTransition(async () => {
      const result = await setTableActive(table.id, !table.active);
      if (result.error) {
        setMessage({ status: "error", text: result.error });
        return;
      }
      setMessage({
        status: "success",
        text: table.active
          ? `Deactivated ${table.name}.`
          : `Reactivated ${table.name}.`,
      });
      router.refresh();
    });
  }

  function handleDeleteTable(table: ManagedTable) {
    setMessage(null);
    startTransition(async () => {
      const result = await deleteTable(table.id);
      if (result.error) {
        setMessage({ status: "error", text: result.error });
        return;
      }
      setMessage({
        status: "success",
        text: `Deleted table ${table.name}.`,
      });
      router.refresh();
    });
  }

  const bulkPreview = bulkTableNamesPreview(
    bulkPrefix,
    Number.parseInt(bulkCount, 10),
    Number.parseInt(bulkStart, 10),
  );

  return (
    <VStack gap={3}>
      {message ? (
        <Banner
          status={message.status === "error" ? "error" : "success"}
          title={message.text}
          collapsible={false}
        />
      ) : null}

      <Grid columns={{ minWidth: 320, max: 2 }} gap={4}>
        <SectionCard title="Floors">
          <HStack gap={2} vAlign="center" hAlign="between" wrap="wrap">
            <Text type="supporting">
              Order sets how rooms are listed on the POS and Tables.
            </Text>
            <Button
              label="Add floor"
              variant="primary"
              size="sm"
              isDisabled={isPending}
              onClick={() => openAddFloor()}
            />
          </HStack>

          {floors.length === 0 ? (
            <Text type="supporting">
              No floors yet. Add your first floor (for example, AC Hall).
            </Text>
          ) : (
            <VStack gap={2}>
              {floors.map((floor, index) => {
                const floorTables = initialTables.filter(
                  (table) => table.floorId === floor.id,
                );
                const activeCount = floorTables.filter((t) => t.active).length;
                const inUseCount = floorTables.filter(
                  (t) => t.active && t.status !== "free",
                ).length;
                const totalCount = floorTables.length;
                const isSelected = floor.id === activeFloorId;

                return (
                  <HStack
                    key={floor.id}
                    gap={2}
                    vAlign="center"
                    hAlign="between"
                    wrap="wrap"
                  >
                    <VStack gap={1} hAlign="start">
                      <Button
                        label={floor.name}
                        variant="secondary"
                        size="sm"
                        className="floor-pick"
                        aria-current={isSelected ? "true" : undefined}
                        onClick={() => setSelectedFloorId(floor.id)}
                      />
                      <Text type="supporting">
                        {`${serviceModeLabel[floor.serviceMode]} · ${totalCount} ${totalCount === 1 ? "table" : "tables"} · ${activeCount} active · ${inUseCount} in use`}
                      </Text>
                    </VStack>
                    <HStack gap={1} vAlign="center" wrap="wrap">
                      <Button
                        label={`Move ${floor.name} up`}
                        size="sm"
                        variant="ghost"
                        isDisabled={isPending || index === 0}
                        onClick={() => handleMoveFloor(index, -1)}
                      >
                        Up
                      </Button>
                      <Button
                        label={`Move ${floor.name} down`}
                        size="sm"
                        variant="ghost"
                        isDisabled={isPending || index === floors.length - 1}
                        onClick={() => handleMoveFloor(index, 1)}
                      >
                        Down
                      </Button>
                      <Button
                        label={`Rename ${floor.name}`}
                        size="sm"
                        variant="secondary"
                        isDisabled={isPending}
                        onClick={() => openRenameFloor(floor)}
                      >
                        Rename
                      </Button>
                      <Button
                        label={`Delete ${floor.name}`}
                        size="sm"
                        variant="secondary"
                        isDisabled={isPending || totalCount > 0}
                        tooltip={
                          totalCount > 0
                            ? "Move or remove all tables before deleting."
                            : undefined
                        }
                        onClick={() => handleDeleteFloor(floor)}
                      >
                        Delete
                      </Button>
                    </HStack>
                  </HStack>
                );
              })}
            </VStack>
          )}
        </SectionCard>

        <SectionCard
          title={activeFloor ? `Tables in ${roomTitle(activeFloor)}` : "Tables"}
        >
          <HStack gap={2} vAlign="center" hAlign="between" wrap="wrap">
            <HStack gap={2} wrap="wrap">
              <Button
                label="Add table"
                variant="primary"
                size="sm"
                isDisabled={isPending || !activeFloor}
                onClick={openAddTable}
              />
              <Button
                label="Add tables in bulk"
                variant="secondary"
                size="sm"
                isDisabled={isPending || !activeFloor}
                onClick={openBulkDialog}
              />
            </HStack>
            <HStack gap={2} vAlign="center" wrap="wrap">
              <Button
                label="Print all table QR codes"
                variant="secondary"
                size="sm"
                href="/admin/floors/qr-sheet"
                target="_blank"
                rel="noopener"
              />
              <Switch
                label="Show inactive"
                value={showInactive}
                onChange={setShowInactive}
              />
            </HStack>
          </HStack>

          {!activeFloor ? (
            <Text type="supporting">Select or create a floor first.</Text>
          ) : tablesOnFloor.length === 0 ? (
            <Text type="supporting">
              No tables on {activeFloor.name}. Add one or create tables in bulk.
            </Text>
          ) : (
            <Table
              data={tablesOnFloor}
              idKey="id"
              hasHover
              columns={[
                {
                  key: "name",
                  header: "Table",
                  renderCell: (row) => (
                    <HStack gap={1} vAlign="center" wrap="wrap">
                      <Text weight="bold">{row.name}</Text>
                      {row.active ? null : (
                        <Badge label="Inactive" variant="neutral" />
                      )}
                    </HStack>
                  ),
                },
                {
                  key: "seats",
                  header: "Seats",
                  renderCell: (row) => `${row.seats} seats`,
                },
                {
                  key: "status",
                  header: "Status",
                  renderCell: (row) => {
                    const label = row.active
                      ? statusLabel[row.status]
                      : "Inactive";
                    return (
                      <HStack gap={1} vAlign="center">
                        <StatusDot
                          variant={statusDotVariant(row)}
                          label={label}
                        />
                        <Text>{label}</Text>
                      </HStack>
                    );
                  },
                },
                qrColumn,
                {
                  key: "id",
                  header: "Actions",
                  // Wide enough that Edit, Deactivate and Delete never cut off.
                  width: { type: "proportional", value: 2, minWidth: 280 },
                  renderCell: (row) => (
                    <HStack gap={1} wrap="wrap">
                      <Button
                        label={`Edit ${row.name}`}
                        size="sm"
                        variant="secondary"
                        isDisabled={isPending}
                        onClick={() => openEditTable(row)}
                      >
                        Edit
                      </Button>
                      <Button
                        label={
                          row.active
                            ? `Deactivate ${row.name}`
                            : `Reactivate ${row.name}`
                        }
                        size="sm"
                        variant="secondary"
                        isDisabled={isPending}
                        tooltip={
                          row.active
                            ? "Hides the table, keeps old bills"
                            : undefined
                        }
                        onClick={() => handleToggleTableActive(row)}
                      >
                        {row.active ? "Deactivate" : "Reactivate"}
                      </Button>
                      {!row.hasBills ? (
                        <Button
                          label={`Delete table ${row.name}`}
                          size="sm"
                          variant="destructive"
                          isDisabled={isPending || row.status !== "free"}
                          tooltip={
                            row.status !== "free"
                              ? "Clear the table status before deleting"
                              : undefined
                          }
                          onClick={() => handleDeleteTable(row)}
                        >
                          Delete table
                        </Button>
                      ) : null}
                    </HStack>
                  ),
                },
              ]}
            />
          )}
        </SectionCard>
      </Grid>

      <AppDialog
        isOpen={floorDialogOpen}
        onOpenChange={setFloorDialogOpen}
        width={420}
        title={editingFloorId ? "Rename floor" : "Add floor"}
        footer={
          <>
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setFloorDialogOpen(false)}
            />
            <Button
              label="Save floor"
              variant="primary"
              isLoading={isPending}
              onClick={handleSaveFloor}
            />
          </>
        }
      >
        <VStack gap={3}>
          {floorError ? (
            <Banner status="error" title={floorError} collapsible={false} />
          ) : null}
          <TextInput
            label="Floor name"
            value={floorName}
            onChange={setFloorName}
            isRequired
            autoComplete="off"
          />
          <Selector
            label="Room type"
            options={serviceModes.map((mode) => ({
              value: mode,
              label: serviceModeLabel[mode],
            }))}
            value={floorMode}
            onChange={(value) => {
              if (value === "table" || value === "counter") {
                setFloorMode(value);
              }
            }}
          />
          <Text type="supporting">
            {floorMode === "counter"
              ? "Guests can sit at a table or anywhere. A table is optional on the bill."
              : "Every dine-in bill in this room needs a table."}
          </Text>
        </VStack>
      </AppDialog>

      <AppDialog
        isOpen={tableDialogOpen}
        onOpenChange={setTableDialogOpen}
        width={440}
        title={editingTableId ? "Edit table" : "Add table"}
        footer={
          <>
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setTableDialogOpen(false)}
            />
            <Button
              label="Save table"
              variant="primary"
              isDisabled={!tableFloorId}
              isLoading={isPending}
              onClick={handleSaveTable}
            />
          </>
        }
      >
        <VStack gap={3}>
          {tableError ? (
            <Banner status="error" title={tableError} collapsible={false} />
          ) : null}
          <RoomPicker
            floors={floors}
            mode={tableMode}
            floorId={tableFloorId}
            onMode={(mode) => {
              setTableMode(mode);
              setTableFloorId(roomFor(mode));
            }}
            onFloor={setTableFloorId}
            onAddRoom={openAddFloor}
          />
          <TextInput
            label="Table name"
            value={tableName}
            onChange={setTableName}
            isRequired
            autoComplete="off"
          />
          <TextInput
            label="Seats"
            inputMode="numeric"
            value={tableSeats}
            onChange={setTableSeats}
            isRequired
          />
        </VStack>
      </AppDialog>

      <AppDialog
        isOpen={bulkOpen}
        onOpenChange={setBulkOpen}
        width={460}
        title="Add tables in bulk"
        footer={
          <>
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setBulkOpen(false)}
            />
            <Button
              label="Create tables"
              variant="primary"
              isDisabled={!bulkFloorId}
              isLoading={isPending}
              onClick={handleBulkCreate}
            />
          </>
        }
      >
        <VStack gap={3}>
          {bulkError ? (
            <Banner status="error" title={bulkError} collapsible={false} />
          ) : null}
          <RoomPicker
            floors={floors}
            mode={bulkMode}
            floorId={bulkFloorId}
            onMode={(mode) => {
              setBulkMode(mode);
              setBulkFloorId(roomFor(mode));
              setBulkPrefix((current) =>
                serviceModes.some((each) => suggestedPrefix(each) === current)
                  ? suggestedPrefix(mode)
                  : current,
              );
            }}
            onFloor={setBulkFloorId}
            onAddRoom={openAddFloor}
          />
          <TextInput
            label="Prefix"
            value={bulkPrefix}
            onChange={setBulkPrefix}
            description={`Example: ${suggestedPrefix(bulkMode)} creates ${suggestedPrefix(bulkMode)}1, ${suggestedPrefix(bulkMode)}2...`}
            isRequired
            autoComplete="off"
          />
          <Grid columns={2} gap={2}>
            <TextInput
              label="Count"
              inputMode="numeric"
              value={bulkCount}
              onChange={setBulkCount}
              isRequired
            />
            <TextInput
              label="Starting number"
              inputMode="numeric"
              value={bulkStart}
              onChange={setBulkStart}
              isRequired
            />
          </Grid>
          <TextInput
            label="Seats per table"
            inputMode="numeric"
            value={bulkSeats}
            onChange={setBulkSeats}
            isRequired
          />
          {bulkPreview ? (
            <Text type="supporting">
              Preview: {bulkPreview}, {bulkSeats || "4"} seats each.
            </Text>
          ) : null}
        </VStack>
      </AppDialog>

      <AppDialog
        isOpen={qrTable !== null}
        onOpenChange={(open) => {
          if (!open) {
            setQrTable(null);
            setQrNotice(null);
          }
        }}
        purpose="info"
        width={420}
        title={qrTable ? `${qrTable.name} QR` : "Table QR"}
        subtitle={qrTable ? `${qrRoom} · /t/${qrTable.qrToken}` : null}
      >
        {qrTable ? (
          <VStack gap={3}>
            {qrPreview && !qrPreview.forPrint ? (
              <Banner
                status="warning"
                title="This QR is not for printing"
                description={QR_NOT_PUBLIC}
                collapsible={false}
              />
            ) : null}
            {qrPreview ? (
              <Thumbnail
                src={qrPreview.src}
                alt={`QR code for ${qrTable.name}`}
                label={`${qrTable.name} ordering link`}
              />
            ) : null}
            <Text type="supporting">Scan to view menu & order</Text>
            <SavedFileNotice saved={qrNotice} />
            <HStack gap={2} wrap="wrap">
              <Button
                label="Copy link"
                variant="secondary"
                onClick={() => {
                  const link = tableOrderUrl(
                    qrTable.qrToken,
                    window.location.origin,
                  );
                  void navigator.clipboard?.writeText(link.url).then(() => {
                    setMessage({
                      status: "success",
                      text: `Copied QR link for ${qrTable.name}.`,
                    });
                  });
                }}
              />
              <Button
                label="Download QR"
                variant="secondary"
                isDisabled={!qrPreview?.forPrint}
                onClick={() => {
                  if (!qrPreview) {
                    return;
                  }
                  void saveQrPng(
                    qrPreview.src,
                    qrDownloadName(restaurantName, qrTable.name, qrRoom),
                  ).then((saved) => setQrNotice(saved));
                }}
              />
              <Button
                label="Print QR card"
                variant="secondary"
                isDisabled={!qrPreview?.forPrint}
                onClick={() => {
                  if (!qrPreview) {
                    return;
                  }
                  printQrCard({
                    restaurantName,
                    tableName: qrTable.name,
                    room: qrRoom,
                    qrDataUrl: qrPreview.src,
                  });
                }}
              />
              <Button
                label="Rotate QR"
                variant="secondary"
                isLoading={isPending}
                onClick={() => {
                  startTransition(async () => {
                    const res = await rotateTableQr(qrTable.id);
                    if (res.error || !res.token) {
                      setMessage({
                        status: "error",
                        text: res.error ?? "QR could not be rotated.",
                      });
                      return;
                    }
                    setQrTable((current) =>
                      current ? { ...current, qrToken: res.token! } : null,
                    );
                    setMessage({
                      status: "success",
                      text: `Rotated QR link for ${qrTable.name}.`,
                    });
                    router.refresh();
                  });
                }}
              />
            </HStack>
          </VStack>
        ) : null}
      </AppDialog>
    </VStack>
  );
}

function savedTableQr(table: {
  id?: string;
  name?: string;
  qr_token?: string;
  qrToken?: string;
}) {
  const id = table.id ?? "";
  const name = table.name ?? "";
  const qrToken = table.qr_token ?? table.qrToken ?? "";
  if (!name || !qrToken) {
    return null;
  }
  return { id, name, qrToken };
}
