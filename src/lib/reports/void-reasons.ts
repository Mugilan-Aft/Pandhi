type Cell = string | number | null;

export type VoidEvent = {
  bill_id: string | null;
  action: string;
  reason: string | null;
  after: unknown;
  at: string;
};

/**
 * The void and return report, with why each bill was voided and, for a bill
 * edited before payment, the bill that replaced it. Read from the bill
 * events, so the large run_report function stays as it is.
 */
export function withVoidReasons(
  rows: Record<string, Cell>[],
  events: readonly VoidEvent[],
): Record<string, Cell>[] {
  const latest = new Map<string, VoidEvent>();
  for (const event of events) {
    if (
      !event.bill_id ||
      (event.action !== "voided" && event.action !== "returned")
    ) {
      continue;
    }
    const seen = latest.get(event.bill_id);
    if (!seen || seen.at < event.at) {
      latest.set(event.bill_id, event);
    }
  }
  return rows.map((row) => {
    const event = latest.get(String(row.id ?? ""));
    const after =
      event?.after && typeof event.after === "object"
        ? (event.after as Record<string, unknown>)
        : {};
    const newBillNo =
      typeof after.linked_bill_no === "string" && event?.action === "voided"
        ? after.linked_bill_no
        : null;
    return { ...row, reason: event?.reason ?? null, newBillNo };
  });
}
