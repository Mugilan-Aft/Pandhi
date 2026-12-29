export type AuditCsvRow = {
  at: string;
  actor: string;
  action: string;
  reason: string;
  billNo: string;
  amountPaise: number | null;
};

function cell(value: string): string {
  return `"${value.replaceAll('"', '""')}"`;
}

/** One row per event. Amounts are copied, never added. */
export function auditCsv(rows: readonly AuditCsvRow[]): string {
  const header = "at,actor,action,reason,bill,amount_paise";
  const lines = rows.map((row) =>
    [
      cell(row.at),
      cell(row.actor),
      cell(row.action),
      cell(row.reason),
      cell(row.billNo),
      row.amountPaise === null ? "" : String(row.amountPaise),
    ].join(","),
  );
  return [header, ...lines].join("\n");
}
