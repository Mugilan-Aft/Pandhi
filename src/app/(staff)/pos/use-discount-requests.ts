"use client";

import { useCallback, useEffect, useState } from "react";

import { createClient } from "@/lib/db/client";
import { subscribeLiveTopic } from "@/lib/live/client";
import type { DiscountRequest } from "@/lib/pos/discount-requests";

/** This cashier's own recent discount requests, kept up to date. */
export function useDiscountRequests(cashierId: string, isActive: boolean) {
  const [requests, setRequests] = useState<DiscountRequest[]>([]);

  const reload = useCallback(async () => {
    const { data } = await createClient()
      .from("discount_requests")
      .select("id, rule_id, order_ref, status, created_at, updated_at")
      .eq("requested_by", cashierId)
      .gte("created_at", new Date(Date.now() - 3 * 60 * 60_000).toISOString())
      .order("created_at", { ascending: false })
      .limit(50);
    if (data) {
      setRequests(
        data.map((row) => ({
          id: row.id,
          ruleId: row.rule_id,
          orderRef: row.order_ref,
          status: row.status,
          createdAt: row.created_at,
          updatedAt: row.updated_at,
        })),
      );
    }
  }, [cashierId]);

  useEffect(() => {
    if (!isActive) {
      return;
    }
    void Promise.resolve().then(reload);
    // A manager's answer is a notice to this cashier.
    return subscribeLiveTopic("notices", {
      onChange: () => {
        void reload();
      },
    });
  }, [isActive, reload]);

  return { requests, reload };
}
