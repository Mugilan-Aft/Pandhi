"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import Link from "next/link";
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  useTransition,
} from "react";

import type { BillActorRole } from "@/app/(staff)/bill-controls";
import {
  FloorMap,
  type FloorRoom,
  type FloorTable,
  type FloorVariant,
  type TableReservation,
} from "@/app/(staff)/floor-map";
import type { TablesHubTab } from "@/app/(staff)/tables/page";
import { SectionCard } from "@/components/staff/section-card";
import {
  acceptCustomerOrder,
  acknowledgeServiceRequest,
  completeServiceRequest,
} from "@/lib/customer/staff-actions";
import { useFloorLive } from "@/lib/floor/connection";
import { compareRooms, toFloorRoom } from "@/lib/floor/admin-schema";
import {
  formatWaitDuration,
  groupRequestsByTable,
  type TableRequestEntry,
} from "@/lib/floor/reservations";
import { createClient } from "@/lib/db/client";
import {
  listKots,
  listUnprintedQrKots,
  markKotPrinted,
} from "@/lib/kitchen/actions";
import { subscribeLiveTopic } from "@/lib/live/client";
import { formatRupees } from "@/lib/money/format";
import { slipsForArrivalPrint } from "@/lib/pos/arrival-kot";
import {
  runKotQueue,
  TILL_PRINTS_KOTS,
} from "@/lib/pos/kitchen-printer-client";
import { PRINT_PAPER, requestPrint } from "@/lib/pos/print-bridge";
import { formatKotSlip } from "@/lib/pos/receipt-slip";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { visibleTableStatus } from "@/lib/floor/table-status";

function playRequestChime(context: AudioContext) {
  const tone = context.createOscillator();
  const level = context.createGain();
  tone.frequency.value = 784;
  level.gain.setValueAtTime(0.05, context.currentTime);
  tone.connect(level);
  level.connect(context.destination);
  tone.start();
  tone.stop(context.currentTime + 0.16);
}

function tableRelationInfo(value: unknown): {
  name: string;
  floorId: string | null;
} {
  if (Array.isArray(value)) {
    return tableRelationInfo(value[0]);
  }
  if (value && typeof value === "object") {
    const row = value as { name?: unknown; floor_id?: unknown };
    return {
      name: typeof row.name === "string" ? row.name : "Table",
      floorId: typeof row.floor_id === "string" ? row.floor_id : null,
    };
  }
  return { name: "Table", floorId: null };
}

type RawTableRequestEntry = Omit<TableRequestEntry, "floorName"> & {
  floorId: string | null;
};

async function fetchTableRequests(
  restaurantId: string,
): Promise<RawTableRequestEntry[]> {
  const db = createClient();
  const [{ data: requestRows }, { data: orderRows }, { data: openBills }] =
    await Promise.all([
      db
        .from("service_requests")
        .select(
          "id, table_id, kind, created_at, acknowledged_at, dining_tables(name, floor_id)",
        )
        .eq("restaurant_id", restaurantId)
        .eq("status", "open")
        .order("created_at", { ascending: true }),
      db
        .from("customer_orders")
        .select(
          "id, table_id, order_ref, created_at, dining_tables(name, floor_id)",
        )
        .eq("restaurant_id", restaurantId)
        .eq("status", "waiting")
        .order("created_at", { ascending: true }),
      db
        .from("bills")
        .select("id, bill_no, table_id, total_paise, created_at")
        .eq("restaurant_id", restaurantId)
        .eq("status", "open")
        .not("table_id", "is", null),
    ]);

  const billByTable = new Map(
    (openBills ?? [])
      .filter((bill) => typeof bill.table_id === "string")
      .map((bill) => [bill.table_id as string, bill]),
  );

  const unprinted = await listUnprintedQrKots().catch(() => ({
    slips: [] as Awaited<ReturnType<typeof listUnprintedQrKots>>["slips"],
    error: null,
  }));
  const unprintedByBill = new Map<
    string,
    { kotId: string; createdAt: string; tableId: string | null }
  >();
  for (const slip of unprinted.slips) {
    // One Requests row per bill — reuse the first unprinted ticket id.
    if (!slip.billNo || unprintedByBill.has(slip.billNo)) {
      continue;
    }
    const bill = (openBills ?? []).find((row) => row.bill_no === slip.billNo);
    if (!bill?.table_id) {
      continue;
    }
    unprintedByBill.set(slip.billNo, {
      kotId: slip.kotId,
      createdAt: bill.created_at,
      tableId: bill.table_id,
    });
  }

  const tableIdsNeedingNames = [
    ...new Set(
      [...unprintedByBill.values()]
        .map((row) => row.tableId)
        .filter((id): id is string => typeof id === "string"),
    ),
  ];
  const { data: tableRows } =
    tableIdsNeedingNames.length > 0
      ? await db
          .from("dining_tables")
          .select("id, name, floor_id")
          .in("id", tableIdsNeedingNames)
      : { data: [] as { id: string; name: string; floor_id: string | null }[] };
  const tableById = new Map(
    (tableRows ?? []).map((row) => [
      row.id,
      { name: row.name, floorId: row.floor_id },
    ]),
  );

  return [
    ...(requestRows ?? []).map((row) => {
      const table = tableRelationInfo(row.dining_tables);
      const bill = billByTable.get(row.table_id);
      const isBill = row.kind === "request_bill";
      return {
        id: row.id,
        entryType: "service_request" as const,
        tableId: row.table_id,
        tableName: table.name,
        floorId: table.floorId,
        kindLabel: isBill
          ? bill
            ? `Bill requested · ${bill.bill_no} · ${formatRupees(bill.total_paise)}`
            : "Bill requested"
          : "Call staff",
        createdAt: row.created_at,
        acknowledgedAt: row.acknowledged_at,
        billId: bill?.id ?? null,
        billNo: bill?.bill_no ?? null,
        totalPaise: bill?.total_paise ?? null,
      };
    }),
    ...(orderRows ?? []).map((row) => {
      const table = tableRelationInfo(row.dining_tables);
      const bill = billByTable.get(row.table_id);
      return {
        id: row.id,
        entryType: "customer_order" as const,
        tableId: row.table_id,
        tableName: table.name,
        floorId: table.floorId,
        kindLabel: "QR order waiting approval",
        createdAt: row.created_at,
        acknowledgedAt: null,
        billId: bill?.id ?? null,
        billNo: bill?.bill_no ?? null,
        totalPaise: bill?.total_paise ?? null,
      };
    }),
    ...[...unprintedByBill.entries()].map(([billNo, meta]) => {
      const table = meta.tableId ? tableById.get(meta.tableId) : null;
      const bill = (openBills ?? []).find((row) => row.bill_no === billNo);
      return {
        id: meta.kotId,
        entryType: "unprinted_kot" as const,
        tableId: meta.tableId ?? "",
        tableName: table?.name ?? "Table",
        floorId: table?.floorId ?? null,
        kindLabel: `KOT not printed · ${billNo}`,
        createdAt: meta.createdAt,
        acknowledgedAt: null,
        billId: bill?.id ?? null,
        billNo,
        totalPaise: bill?.total_paise ?? null,
      };
    }),
  ];
}

function toRawRequests(
  items: readonly TableRequestEntry[],
  rooms: readonly FloorRoom[],
): RawTableRequestEntry[] {
  const floorByName = new Map(rooms.map((room) => [room.name, room.id]));
  return items.map((item) => ({
    id: item.id,
    entryType: item.entryType,
    tableId: item.tableId,
    tableName: item.tableName,
    floorId: item.floorName ? (floorByName.get(item.floorName) ?? null) : null,
    kindLabel: item.kindLabel,
    createdAt: item.createdAt,
    acknowledgedAt: item.acknowledgedAt,
    billId: item.billId ?? null,
    billNo: item.billNo ?? null,
    totalPaise: item.totalPaise ?? null,
  }));
}

export function TablesHub({
  restaurantId,
  role,
  initialTab,
  initialRooms,
  initialTables,
  variants,
  initialRequests,
  restaurantName,
}: {
  restaurantId: string;
  role: BillActorRole | "captain" | null;
  initialTab: TablesHubTab;
  initialRooms: FloorRoom[];
  initialTables: FloorTable[];
  variants: FloorVariant[];
  initialRequests: TableRequestEntry[];
  restaurantName: string;
}) {
  const { tick } = useFloorLive();
  const [tab, setTab] = useState<TablesHubTab>(initialTab);
  const [rooms, setRooms] = useState(initialRooms);
  const [tables, setTables] = useState(initialTables);
  const [rawRequests, setRawRequests] = useState<RawTableRequestEntry[]>(() =>
    toRawRequests(initialRequests, initialRooms),
  );
  const [muted, setMuted] = useState(false);
  const [nowMs, setNowMs] = useState(() => Date.now());
  const [notice, setNotice] = useState<{
    status: "info" | "error" | "success";
    title: string;
  } | null>(null);
  const [isPending, startTransition] = useTransition();

  const audio = useRef<AudioContext | null>(null);
  const roomsRef = useRef(initialRooms);
  const seenRequests = useRef<Set<string> | null>(
    new Set(initialRequests.map((entry) => `${entry.entryType}:${entry.id}`)),
  );

  useEffect(() => {
    roomsRef.current = rooms;
  }, [rooms]);

  const ensureAudioReady = useCallback(() => {
    if (typeof window === "undefined" || typeof AudioContext === "undefined") {
      return null;
    }
    const context = audio.current ?? new AudioContext();
    audio.current = context;
    if (context.state === "suspended") {
      void context.resume().catch(() => {});
    }
    return context;
  }, []);

  useEffect(() => {
    const unlock = () => {
      ensureAudioReady();
    };
    window.addEventListener("pointerdown", unlock, { once: true });
    window.addEventListener("keydown", unlock, { once: true });
    return () => {
      window.removeEventListener("pointerdown", unlock);
      window.removeEventListener("keydown", unlock);
    };
  }, [ensureAudioReady]);

  // Refresh live wait durations every 5 seconds while on the Requests tab.
  useEffect(() => {
    if (tab !== "requests") {
      return;
    }
    const timer = window.setInterval(() => {
      setNowMs(Date.now());
    }, 5_000);
    return () => {
      window.clearInterval(timer);
    };
  }, [tab]);

  // Sync floors, tables, and reservations from existing realtime tick + local actions.
  useEffect(() => {
    let cancelled = false;
    const db = createClient();

    async function loadTablesAndReservations() {
      await db.schema("app").rpc("expire_stale_reservations");
      const [floorsRes, tablesRes, reservationsRes] = await Promise.all([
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
            "id, table_id, guest_name, phone, party_size, reserved_for, grace_minutes, status, dining_tables(name, floor_id)",
          )
          .eq("restaurant_id", restaurantId)
          .in("status", [
            "active",
            "seated",
            "no_show",
            "cancelled",
            "released",
          ])
          .order("reserved_for", { ascending: true })
          .limit(200),
      ]);

      if (cancelled) {
        return;
      }

      const nextRooms: FloorRoom[] = (floorsRes.data ?? [])
        .map(toFloorRoom)
        .sort(compareRooms);
      if (floorsRes.data) {
        setRooms(nextRooms);
      }

      const activeReservationByTable = new Map<string, TableReservation>();
      for (const row of reservationsRes.data ?? []) {
        if (row.status === "active") {
          activeReservationByTable.set(row.table_id, {
            id: row.id,
            guestName: row.guest_name,
            phone: row.phone,
            partySize: row.party_size,
            reservedFor: row.reserved_for,
            graceMinutes: row.grace_minutes,
          });
        }
      }

      if (tablesRes.data) {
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
                    reservation: activeReservationByTable.get(row.id) ?? null,
                  },
                ]
              : [],
          ),
        );
      }
    }

    void loadTablesAndReservations();
    return () => {
      cancelled = true;
    };
  }, [restaurantId, tick]);

  const applyFetchedRequests = useCallback(
    (nextEntries: RawTableRequestEntry[]) => {
      const currentKeys = new Set(
        nextEntries.map((entry) => `${entry.entryType}:${entry.id}`),
      );
      const hasNew =
        seenRequests.current !== null &&
        nextEntries.some(
          (entry) =>
            !seenRequests.current?.has(`${entry.entryType}:${entry.id}`),
        );
      seenRequests.current = currentKeys;

      if (hasNew && !muted && audio.current) {
        if (audio.current.state === "suspended") {
          void audio.current
            .resume()
            .then(() => {
              if (audio.current) {
                playRequestChime(audio.current);
              }
            })
            .catch(() => {});
        } else {
          playRequestChime(audio.current);
        }
      }

      setRawRequests(nextEntries);
    },
    [muted],
  );

  const refreshRequestsNow = useCallback(async () => {
    const nextEntries = await fetchTableRequests(restaurantId);
    applyFetchedRequests(nextEntries);
  }, [applyFetchedRequests, restaurantId]);

  useEffect(() => {
    let stopped = false;

    const load = async () => {
      const nextEntries = await fetchTableRequests(restaurantId);
      if (stopped) {
        return;
      }
      applyFetchedRequests(nextEntries);
    };

    void load();
    const unsubService = subscribeLiveTopic("service", {
      onChange: () => {
        void load();
      },
    });
    // Arrival KOT print state (printed_at) rides the kitchen tick.
    const unsubKitchen = subscribeLiveTopic("kitchen", {
      onChange: () => {
        void load();
      },
    });

    return () => {
      stopped = true;
      unsubService();
      unsubKitchen();
    };
  }, [applyFetchedRequests, restaurantId]);

  const requests: TableRequestEntry[] = useMemo(() => {
    const floorNameMap = new Map(rooms.map((room) => [room.id, room.name]));
    return rawRequests.map((entry) => ({
      id: entry.id,
      entryType: entry.entryType,
      tableId: entry.tableId,
      tableName: entry.tableName,
      floorName: entry.floorId
        ? (floorNameMap.get(entry.floorId) ?? null)
        : null,
      kindLabel: entry.kindLabel,
      createdAt: entry.createdAt,
      acknowledgedAt: entry.acknowledgedAt,
      billId: entry.billId ?? null,
      billNo: entry.billNo ?? null,
      totalPaise: entry.totalPaise ?? null,
    }));
  }, [rawRequests, rooms]);

  async function reprintMissedKots(billId: string, billNo: string) {
    setNotice(null);
    if (TILL_PRINTS_KOTS) {
      const status = await runKotQueue();
      setNotice(
        status?.state === "ok"
          ? { status: "success", title: "Every kitchen ticket has printed." }
          : {
              status: "error",
              title: status?.message ?? "The KOTs could not be printed.",
            },
      );
      await refreshRequestsNow();
      return;
    }
    const loaded = await listKots(billId);
    if (loaded.error) {
      setNotice({ status: "error", title: loaded.error });
      return;
    }
    const pending = slipsForArrivalPrint(loaded.slips);
    if (pending.length === 0) {
      setNotice({
        status: "success",
        title: `No unprinted kitchen tickets for ${billNo}.`,
      });
      await refreshRequestsNow();
      return;
    }
    for (const slip of pending) {
      const printed = await requestPrint({
        kind: "kot",
        paper: PRINT_PAPER,
        billId,
        text: formatKotSlip(slip, 48),
      });
      if (printed.error) {
        setNotice({ status: "error", title: printed.error });
        return;
      }
      const marked = await markKotPrinted(slip.kotId);
      if (marked.error) {
        setNotice({ status: "error", title: marked.error });
        return;
      }
    }
    setNotice({
      status: "success",
      title: `Re-printed ${pending.length} kitchen ticket(s) for ${billNo}.`,
    });
    await refreshRequestsNow();
  }

  const groupedRequests = useMemo(
    () => groupRequestsByTable(requests),
    [requests],
  );

  return (
    <VStack gap={4}>
      <HStack gap={3} vAlign="center" hAlign="between" wrap="wrap">
        <ChoiceButtons
          label="Tables workspace sections"
          appearance="tabs"
          className="tables-hub-tabs"
          value={tab}
          onChange={(next) => setTab(next as TablesHubTab)}
          options={[
            { value: "floor", label: "Floor" },
            {
              value: "requests",
              label:
                requests.length > 0
                  ? `Requests (${requests.length})`
                  : "Requests",
            },
          ]}
        />
        {tab === "floor" && (role === "owner" || role === "manager") ? (
          <Button
            label="Manage tables"
            as={Link}
            href="/admin/floors"
            variant="secondary"
            size="sm"
          />
        ) : null}
      </HStack>

      {notice ? (
        <Banner
          status={notice.status}
          title={notice.title}
          collapsible={false}
          isDismissable
          onDismiss={() => setNotice(null)}
        />
      ) : null}

      {tab === "floor" ? (
        <VStack gap={3}>
          <FloorMap
            rooms={rooms}
            tables={tables}
            variants={variants}
            role={role}
            restaurantName={restaurantName}
            showQrDownload
          />
        </VStack>
      ) : null}

      {tab === "requests" ? (
        <VStack gap={3}>
          <HStack gap={2} vAlign="center" hAlign="between" wrap="wrap">
            <Text type="supporting">
              Customer QR requests grouped by table, oldest first.
            </Text>
            <Button
              label={muted ? "Sound muted" : "Sound on"}
              size="sm"
              variant={muted ? "secondary" : "primary"}
              onClick={() => {
                ensureAudioReady();
                setMuted((current) => !current);
              }}
            />
          </HStack>

          {groupedRequests.length === 0 ? (
            <Banner
              status="info"
              title="No open requests"
              description="Customer table calls, bill requests, and pending QR orders appear here live."
              collapsible={false}
            />
          ) : (
            groupedRequests.map((group) => (
              <SectionCard
                key={group.tableId}
                title={[
                  group.tableName,
                  group.floorName,
                  `Waited ${formatWaitDuration(group.oldestCreatedAt, nowMs)}`,
                ]
                  .filter(Boolean)
                  .join(" · ")}
              >
                <VStack gap={3}>
                  {group.items.map((item) => (
                    <HStack
                      key={`${item.entryType}:${item.id}`}
                      gap={3}
                      vAlign="center"
                      hAlign="between"
                      wrap="wrap"
                    >
                      <HStack gap={2} vAlign="center" wrap="wrap">
                        <Text weight="bold">{item.kindLabel}</Text>
                        <Badge
                          label={`Waited ${formatWaitDuration(item.createdAt, nowMs)}`}
                          variant="warning"
                        />
                        {item.acknowledgedAt ? (
                          <Badge label="Acknowledged" variant="success" />
                        ) : null}
                      </HStack>

                      {item.entryType === "service_request" ? (
                        <HStack gap={2} wrap="wrap">
                          <Button
                            label={`Acknowledge ${group.tableName} ${item.kindLabel}`}
                            variant="secondary"
                            size="sm"
                            isDisabled={
                              isPending || Boolean(item.acknowledgedAt)
                            }
                            onClick={() => {
                              setNotice(null);
                              startTransition(async () => {
                                const result = await acknowledgeServiceRequest(
                                  item.id,
                                );
                                if (result.error) {
                                  setNotice({
                                    status: "error",
                                    title: result.error,
                                  });
                                  return;
                                }
                                await refreshRequestsNow();
                              });
                            }}
                          >
                            Acknowledge
                          </Button>
                          <Button
                            label={`Done ${group.tableName} ${item.kindLabel}`}
                            variant="primary"
                            size="sm"
                            isDisabled={isPending}
                            onClick={() => {
                              setNotice(null);
                              startTransition(async () => {
                                const result = await completeServiceRequest(
                                  item.id,
                                );
                                if (result.error) {
                                  setNotice({
                                    status: "error",
                                    title: result.error,
                                  });
                                  return;
                                }
                                await refreshRequestsNow();
                              });
                            }}
                          >
                            Done
                          </Button>
                        </HStack>
                      ) : item.entryType === "customer_order" ? (
                        <Button
                          label={`Accept ${group.tableName}`}
                          variant="primary"
                          size="sm"
                          isDisabled={isPending}
                          onClick={() => {
                            setNotice(null);
                            startTransition(async () => {
                              const result = await acceptCustomerOrder(item.id);
                              if (result.error) {
                                setNotice({
                                  status: "error",
                                  title: result.error,
                                });
                                return;
                              }
                              await refreshRequestsNow();
                            });
                          }}
                        >
                          Accept order
                        </Button>
                      ) : (
                        <Button
                          label={`Re-print KOT ${item.billNo ?? group.tableName}`}
                          variant="primary"
                          size="sm"
                          isDisabled={isPending || !item.billId}
                          onClick={() => {
                            if (!item.billId) {
                              return;
                            }
                            startTransition(async () => {
                              await reprintMissedKots(
                                item.billId as string,
                                item.billNo ?? group.tableName,
                              );
                            });
                          }}
                        >
                          Re-print KOT
                        </Button>
                      )}
                    </HStack>
                  ))}
                </VStack>
              </SectionCard>
            ))
          )}
        </VStack>
      ) : null}
    </VStack>
  );
}
