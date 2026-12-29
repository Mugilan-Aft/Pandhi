import type { ReportResult } from "@/lib/reports/schema";

function cell(value: string | number | null | undefined): string {
  const text = value === null || value === undefined ? "" : String(value);
  if (/[",\n]/.test(text)) {
    return `"${text.replaceAll('"', '""')}"`;
  }
  return text;
}

/** One server amount, shown in rupees for a file. Totals are not added here. */
export function rupeeCell(paise: number): string {
  const negative = paise < 0;
  const absolute = Math.abs(paise);
  const whole = Math.trunc(absolute / 100);
  const fraction = absolute % 100;
  return `${negative ? "-" : ""}${whole}.${fraction.toString().padStart(2, "0")}`;
}

export function reportToCsv(report: ReportResult): string {
  const rows = report.rows;
  const headers = rows[0] ? Object.keys(rows[0]) : ["id"];
  const lines = [headers.join(",")];
  for (const row of rows) {
    lines.push(headers.map((header) => cell(row[header] ?? null)).join(","));
  }
  return lines.join("\n");
}

export function gstCsv(gstin: string, report: ReportResult): string {
  const headers = [
    "GSTIN",
    "Invoice number",
    "Invoice date",
    "Rate basis points",
    "Taxable value",
    "CGST",
    "SGST",
    "IGST",
    "Invoice total",
  ];
  const lines = [headers.join(",")];
  for (const row of report.rows) {
    lines.push(
      [
        cell(gstin),
        cell(row.billNo ?? null),
        cell(row.businessDate ?? null),
        cell(row.rateBp ?? null),
        cell(
          typeof row.taxablePaise === "number"
            ? rupeeCell(row.taxablePaise)
            : null,
        ),
        cell(
          typeof row.cgstPaise === "number" ? rupeeCell(row.cgstPaise) : null,
        ),
        cell(
          typeof row.sgstPaise === "number" ? rupeeCell(row.sgstPaise) : null,
        ),
        cell(
          typeof row.igstPaise === "number" ? rupeeCell(row.igstPaise) : null,
        ),
        cell(
          typeof row.invoicePaise === "number"
            ? rupeeCell(row.invoicePaise)
            : null,
        ),
      ].join(","),
    );
  }
  return lines.join("\n");
}

export async function reportToXlsx(report: ReportResult): Promise<Uint8Array> {
  const ExcelJS = await import("exceljs");
  const book = new ExcelJS.Workbook();
  const sheet = book.addWorksheet(report.kind);
  const headers = report.rows[0] ? Object.keys(report.rows[0]) : ["id"];
  sheet.addRow(headers);
  for (const row of report.rows) {
    sheet.addRow(headers.map((header) => row[header] ?? null));
  }
  const buffer = await book.xlsx.writeBuffer();
  return new Uint8Array(buffer);
}
