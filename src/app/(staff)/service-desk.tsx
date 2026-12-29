"use client";

import { Button } from "@astryxdesign/core/Button";
import Link from "next/link";
import { useEffect, useState } from "react";

import { CountAnchor } from "@/components/staff/count-anchor";
import { AppIcon } from "@/components/icons/app-icon";
import { createClient } from "@/lib/db/client";
import { subscribeLiveTopic } from "@/lib/live/client";

export function ServiceDesk({ restaurantId }: { restaurantId: string }) {
  const [count, setCount] = useState(0);

  useEffect(() => {
    const db = createClient();
    let stopped = false;

    const load = async () => {
      const [{ count: requestCount }, { count: orderCount }] =
        await Promise.all([
          db
            .from("service_requests")
            .select("id", { count: "exact", head: true })
            .eq("restaurant_id", restaurantId)
            .eq("status", "open"),
          db
            .from("customer_orders")
            .select("id", { count: "exact", head: true })
            .eq("restaurant_id", restaurantId)
            .eq("status", "waiting"),
        ]);
      if (stopped) {
        return;
      }
      setCount((requestCount ?? 0) + (orderCount ?? 0));
    };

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

  return (
    <CountAnchor count={count} tone="warning">
      <Button
        label={count > 0 ? `Requests, ${count} open` : "Requests"}
        as={Link}
        href="/tables?tab=requests"
        variant="ghost"
        size="lg"
        icon={<AppIcon name="requests" />}
        className="staff-requests-button"
      >
        Requests
      </Button>
    </CountAnchor>
  );
}
