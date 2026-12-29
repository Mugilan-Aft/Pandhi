"use client";

import { useEffect, useRef } from "react";

import { createClient } from "@/lib/db/client";
import { subscribeLiveTopic } from "@/lib/live/client";

export type BillRequestOpen = {
  requestId: string;
  billId: string;
  billNo: string;
  totalPaise: number;
  tableId: string;
  tableName: string;
};

/**
 * Watches QR "Request bill" rows and hands each new one to the register so
 * it can open a workspace tab with that table's bill — without navigating
 * away from an in-progress checkout.
 */
export function BillRequestOpener({
  restaurantId,
  onRequest,
}: {
  restaurantId: string | null;
  onRequest: (request: BillRequestOpen) => void;
}) {
  const seen = useRef<Set<string> | null>(null);
  const onRequestRef = useRef(onRequest);

  useEffect(() => {
    onRequestRef.current = onRequest;
  }, [onRequest]);

  useEffect(() => {
    if (!restaurantId) {
      return;
    }
    let stopped = false;

    async function load() {
      const db = createClient();
      const { data: requests } = await db
        .from("service_requests")
        .select("id, table_id, created_at, dining_tables(name)")
        .eq("restaurant_id", restaurantId as string)
        .eq("status", "open")
        .eq("kind", "request_bill")
        .order("created_at", { ascending: true });

      if (stopped) {
        return;
      }

      const rows = requests ?? [];
      if (seen.current === null) {
        // First pass: remember existing requests so a page reload does not
        // re-open tabs for bills already requested earlier.
        seen.current = new Set(rows.map((row) => row.id));
        return;
      }

      for (const row of rows) {
        if (seen.current.has(row.id)) {
          continue;
        }
        seen.current.add(row.id);

        const { data: bill } = await db
          .from("bills")
          .select("id, bill_no, total_paise")
          .eq("restaurant_id", restaurantId as string)
          .eq("table_id", row.table_id)
          .eq("status", "open")
          .order("created_at", { ascending: false })
          .limit(1)
          .maybeSingle();

        if (stopped || !bill) {
          continue;
        }

        const tableName = tableNameOf(row.dining_tables);
        onRequestRef.current({
          requestId: row.id,
          billId: bill.id,
          billNo: bill.bill_no,
          totalPaise: bill.total_paise,
          tableId: row.table_id,
          tableName,
        });
      }

      // Drop closed request ids so a later re-request can open again.
      const openIds = new Set(rows.map((row) => row.id));
      for (const id of [...seen.current]) {
        if (!openIds.has(id)) {
          seen.current.delete(id);
        }
      }
    }

    void load();
    const unsubscribe = subscribeLiveTopic("service", {
      onChange: () => {
        void load();
      },
    });
    return () => {
      stopped = true;
      unsubscribe();
    };
  }, [restaurantId]);

  return null;
}

function tableNameOf(value: unknown): string {
  if (Array.isArray(value)) {
    return tableNameOf(value[0]);
  }
  if (value && typeof value === "object") {
    const name = (value as { name?: unknown }).name;
    if (typeof name === "string" && name.trim()) {
      return name;
    }
  }
  return "Table";
}
