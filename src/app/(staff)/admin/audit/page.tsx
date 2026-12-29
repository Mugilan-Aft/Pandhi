import { Suspense } from "react";
import { Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { AuditLog, type AuditEvent } from "@/app/(staff)/admin/audit/audit-log";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { staffDisplayLabel } from "@/lib/auth/staff";
import { createClient } from "@/lib/db/server";
import { formatPaise } from "@/lib/money/format";
import { PageLoader } from "@/components/staff/page-loader";

export default function AuditPage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <AuditContent />
    </Suspense>
  );
}

/** The money an event is about: a discount, a payment, or the bill total. */
function amountOf(after: unknown): number | null {
  if (!after || typeof after !== "object") {
    return null;
  }
  const record = after as Record<string, unknown>;
  const key = ["discount_paise", "amount_paise", "total_paise"].find(
    (name) => name in record,
  );
  if (!key) {
    return null;
  }
  const value = record[key];
  if (typeof value === "number") {
    return value;
  }
  if (typeof value === "string" && /^-?\d+$/.test(value)) {
    return Number(value);
  }
  return null;
}

function dayIn(at: string, timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date(at));
}

async function AuditContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/audit"],
    "/admin/audit",
  );
  const db = await createClient();
  const [
    { data: restaurant },
    { data: people },
    { data: events },
    { data: settingsEvents },
  ] = await Promise.all([
    db
      .from("restaurants")
      .select("timezone")
      .eq("id", staff.restaurantId)
      .maybeSingle(),
    db
      .from("staff")
      .select("user_id, role, display_name")
      .eq("restaurant_id", staff.restaurantId),
    db
      .from("bill_events")
      .select(
        "id, at, action, reason, actor_id, before, after, bills(bill_no), dining_tables(name)",
      )
      .eq("restaurant_id", staff.restaurantId)
      .order("at", { ascending: false })
      .limit(450),
    db
      .from("settings_events")
      .select("id, at, action, actor_id, before, after")
      .eq("restaurant_id", staff.restaurantId)
      .order("at", { ascending: false })
      .limit(100),
  ]);

  const timeZone = restaurant?.timezone ?? "Asia/Kolkata";
  const labels = new Map(
    (people ?? []).map((person) => [
      person.user_id,
      staffDisplayLabel(person.display_name, person.role),
    ]),
  );
  const settingsRows: AuditEvent[] = (settingsEvents ?? []).map((event) => ({
    id: event.id,
    at: event.at,
    action: event.action,
    reason: settingsReason(event.action, event.before, event.after),
    actorId: event.actor_id ?? "",
    actorLabel: labels.get(event.actor_id ?? "") ?? "Staff",
    billNo: "Restaurant settings",
    amountPaise: null,
    day: dayIn(event.at, timeZone),
  }));
  const billRows: AuditEvent[] = (events ?? []).map((event) => {
    const bill = event.bills;
    const table = event.dining_tables;
    const billNo =
      bill && typeof bill === "object" && "bill_no" in bill
        ? String(bill.bill_no)
        : table && typeof table === "object" && "name" in table
          ? `Table ${String(table.name)}`
          : "Table";
    return {
      id: event.id,
      at: event.at,
      action: event.action,
      reason:
        event.reason ?? printReason(event.action, event.before, event.after),
      actorId: event.actor_id ?? "",
      actorLabel: labels.get(event.actor_id ?? "") ?? "Staff",
      billNo,
      amountPaise: amountOf(event.after),
      day: dayIn(event.at, timeZone),
    };
  });
  const rows = [...billRows, ...settingsRows].sort((a, b) =>
    a.at < b.at ? 1 : a.at > b.at ? -1 : 0,
  );
  const actionNames = [...new Set(rows.map((row) => row.action))].sort();

  return (
    <VStack gap={3}>
      <Text>
        Bill edits, deletes and returns, the requests that led to them, prints
        and changes after a print, discounts, UPI payments taken without a UTR,
        and settings changes, each with who did it, when, the amount and the
        reason.
      </Text>
      <AuditLog
        events={rows}
        actors={(people ?? []).map((person) => ({
          value: person.user_id,
          label: labels.get(person.user_id) ?? person.role,
        }))}
        actions={actionNames.map((name) => ({ value: name, label: name }))}
      />
    </VStack>
  );
}

/** A readable line for a print, or for a change after one. */
function printReason(action: string, before: unknown, after: unknown): string {
  const from = amountOf(before);
  switch (action) {
    case "bill_printed":
      return (after as { status?: unknown } | null)?.status === "open"
        ? "Printed before payment"
        : "Reprinted after payment";
    case "bill_print_failed":
      return "Printed: no. The printer failed";
    case "changed_after_print":
      return from === null
        ? "Total changed after the bill was printed"
        : `Total changed after the bill was printed, from ${formatPaise(from)}`;
    case "print_change_approved":
      return "Paid after the printed total changed";
    default:
      return "";
  }
}

/** A readable line for a settings change. */
function settingsReason(
  action: string,
  before: unknown,
  after: unknown,
): string {
  if (action === "staff_archived" || action === "staff_deleted") {
    const name =
      before && typeof before === "object"
        ? (before as { display_name?: unknown }).display_name
        : null;
    return `Team member deleted: ${typeof name === "string" ? name : "unknown"}${
      action === "staff_archived" ? " (records kept)" : ""
    }`;
  }
  if (action === "logo_changed") {
    return "New shop logo";
  }
  if (action === "logo_removed") {
    return "Shop logo removed";
  }
  if (action === "print_logo_changed") {
    const on =
      after && typeof after === "object" && !Array.isArray(after)
        ? (after as { print_logo?: unknown }).print_logo === true
        : false;
    return `Print logo on bill: ${on ? "on" : "off"}`;
  }
  return action;
}
