"use client";

import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useEffect, useState } from "react";

import { AppIcon } from "@/components/icons/app-icon";
import { CountAnchor } from "@/components/staff/count-anchor";
import { IconButton } from "@/components/staff/icon-button";

import { approveBillAction } from "@/lib/billing/actions";
import { markNotificationRead } from "@/lib/notifications/actions";
import { createClient } from "@/lib/db/client";
import { formatPaise } from "@/lib/money/format";
import { decideDiscount } from "@/lib/pos/actions";
import { subscribeLiveTopic } from "@/lib/live/client";
import { AppDialog } from "@/components/staff/app-dialog";

type Notice = {
  id: string;
  action: string;
  title: string;
  body: string;
  read_at: string | null;
  created_at: string;
};

const filters = [
  { id: "all", label: "All" },
  { id: "unread", label: "Unread" },
  { id: "void", label: "Voids" },
  { id: "return", label: "Returns" },
  { id: "edit", label: "Edits" },
  { id: "discount", label: "Discounts" },
] as const;

type FilterId = (typeof filters)[number]["id"];

function matches(notice: Notice, filter: FilterId): boolean {
  if (filter === "all") {
    return true;
  }
  if (filter === "unread") {
    return notice.read_at === null;
  }
  if (filter === "void") {
    return notice.action.startsWith("void");
  }
  if (filter === "return") {
    return notice.action.startsWith("return");
  }
  if (filter === "discount") {
    return notice.action.startsWith("discount");
  }
  return notice.action.startsWith("edit") || notice.action === "reissued";
}

type PendingRequest = {
  id: string;
  action: string;
  reason: string;
  reason_code: string;
};

type DiscountAsk = {
  id: string;
  ruleName: string;
  reason: string;
  subtotalPaise: number;
  askedBy: string;
};

export function NotificationCentre({
  userId,
  role,
}: {
  userId: string;
  role: "owner" | "manager" | "cashier" | "captain";
}) {
  const canApprove = role === "owner" || role === "manager";
  const [open, setOpen] = useState(false);
  const [filter, setFilter] = useState<FilterId>("all");
  const [rows, setRows] = useState<Notice[]>([]);
  const [requests, setRequests] = useState<PendingRequest[]>([]);
  const [asks, setAsks] = useState<DiscountAsk[]>([]);
  const [requestMessage, setRequestMessage] = useState<string | null>(null);

  useEffect(() => {
    const db = createClient();
    let stopped = false;

    const load = async () => {
      const { data } = await db
        .from("notifications")
        .select("id, action, title, body, read_at, created_at")
        .eq("user_id", userId)
        .order("created_at", { ascending: false })
        .limit(50);
      if (!stopped && data) {
        setRows(data);
      }
      if (canApprove) {
        const pending = await db
          .from("bill_action_requests")
          .select("id, action, reason, reason_code")
          .eq("status", "pending")
          .order("created_at", { ascending: false })
          .limit(20);
        if (!stopped && pending.data) {
          setRequests(pending.data);
        }
        const [asked, people] = await Promise.all([
          db
            .from("discount_requests")
            .select(
              "id, reason, subtotal_paise, requested_by, discount_rules(name)",
            )
            .eq("status", "pending")
            // The server answers none that is older.
            .gte(
              "created_at",
              new Date(Date.now() - 2 * 60 * 60_000).toISOString(),
            )
            .order("created_at", { ascending: true })
            .limit(20),
          db.from("staff").select("user_id, display_name"),
        ]);
        if (!stopped && asked.data) {
          setAsks(
            asked.data.map((row) => ({
              id: row.id,
              ruleName: row.discount_rules?.name ?? "Discount",
              reason: row.reason,
              subtotalPaise: row.subtotal_paise,
              askedBy:
                people.data?.find(
                  (person) => person.user_id === row.requested_by,
                )?.display_name || "A cashier",
            })),
          );
        }
      }
    };

    void load();
    const unsubscribe = subscribeLiveTopic("notices", {
      onChange: () => {
        void load();
      },
    });

    return () => {
      stopped = true;
      unsubscribe();
    };
  }, [canApprove, userId]);

  function answer(ask: DiscountAsk, approve: boolean) {
    void decideDiscount({ requestId: ask.id, approve }).then((result) => {
      setRequestMessage(
        result.error ??
          (approve
            ? `${ask.ruleName} approved. ${ask.askedBy} can add it now.`
            : `${ask.ruleName} declined.`),
      );
      if (!result.error) {
        setAsks((current) => current.filter((row) => row.id !== ask.id));
      }
    });
  }

  const unread = rows.filter((row) => row.read_at === null).length;
  const visible = rows.filter((row) => matches(row, filter));

  return (
    <>
      <CountAnchor count={unread} tone="error">
        <IconButton
          label={
            unread > 0
              ? `Notifications, ${unread} unread`
              : "Notifications, no unread"
          }
          icon={<AppIcon name="notifications" />}
          onClick={() => setOpen(true)}
        />
      </CountAnchor>
      <AppDialog
        isOpen={open}
        onOpenChange={setOpen}
        width={560}
        maxHeight="85dvh"
        title="Notifications"
      >
        <VStack gap={2}>
          <HStack gap={2}>
            {filters.map((item) => (
              <Button
                key={item.id}
                label={item.label}
                size="sm"
                variant={filter === item.id ? "primary" : "secondary"}
                onClick={() => setFilter(item.id)}
              />
            ))}
          </HStack>
          {canApprove ? (
            <>
              <Text>Waiting for approval</Text>
              {asks.map((ask) => (
                <VStack key={ask.id} gap={1}>
                  <Text>
                    {ask.askedBy} asks for {ask.ruleName} on an order of{" "}
                    {formatPaise(ask.subtotalPaise)}. {ask.reason}
                  </Text>
                  <HStack gap={2}>
                    <Button
                      label={`Approve ${ask.ruleName}`}
                      size="sm"
                      variant="primary"
                      onClick={() => answer(ask, true)}
                    />
                    <Button
                      label={`Decline ${ask.ruleName}`}
                      size="sm"
                      variant="secondary"
                      onClick={() => answer(ask, false)}
                    />
                  </HStack>
                </VStack>
              ))}
              {requests.length + asks.length === 0 ? (
                <Text type="supporting">No requests are waiting.</Text>
              ) : (
                requests.map((request) => (
                  <VStack key={request.id} gap={1}>
                    <Text>
                      {request.action}. {request.reason_code}. {request.reason}
                    </Text>
                    <Button
                      label="Approve"
                      size="sm"
                      onClick={() => {
                        void approveBillAction({ requestId: request.id }).then(
                          (result) => {
                            setRequestMessage(
                              result.error ??
                                "Approved and written to the audit log.",
                            );
                            if (!result.error) {
                              setRequests((current) =>
                                current.filter((row) => row.id !== request.id),
                              );
                            }
                          },
                        );
                      }}
                    />
                  </VStack>
                ))
              )}
              {requestMessage ? <Text>{requestMessage}</Text> : null}
            </>
          ) : null}
          {visible.length === 0 ? (
            <Text>No notifications in this filter.</Text>
          ) : (
            visible.map((notice) => (
              <VStack key={notice.id} gap={1}>
                <Text>
                  {notice.read_at ? "Read" : "Unread"}. {notice.title}
                </Text>
                <Text type="supporting">{notice.body}</Text>
                {notice.read_at ? null : (
                  <Button
                    label="Mark read"
                    size="sm"
                    variant="secondary"
                    onClick={() => {
                      setRows((current) =>
                        current.map((row) =>
                          row.id === notice.id
                            ? { ...row, read_at: new Date().toISOString() }
                            : row,
                        ),
                      );
                      void markNotificationRead(notice.id);
                    }}
                  />
                )}
              </VStack>
            ))
          )}
        </VStack>
      </AppDialog>
    </>
  );
}
