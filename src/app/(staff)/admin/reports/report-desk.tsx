"use client";

import { Button } from "@astryxdesign/core/Button";
import { Selector } from "@astryxdesign/core/Selector";
import { DateRangeInput } from "@astryxdesign/core/DateRangeInput";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { useState } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";
import {
  displayRange,
  presetRange,
  REPORT_PRESETS,
  reportPresetLabel,
  type IsoDate,
} from "@/lib/reports/date-range";
import {
  exportGstCsv,
  exportReportCsv,
  exportReportXlsx,
  loadExceptions,
  loadReport,
} from "@/lib/reports/actions";
import { ExceptionsCard } from "@/app/(staff)/admin/reports/exceptions-card";
import { RevisedBillsCard } from "@/app/(staff)/admin/reports/revised-bills-card";
import { loadRevisedBills } from "@/lib/reports/revision-actions";
import {
  reportKindLabel,
  reportKinds,
  type ExceptionSummary,
  type ReportDirectory,
  type ReportKind,
  type ReportResult,
} from "@/lib/reports/schema";
import { dataUrlBytes, saveFile, saveText } from "@/lib/files/save-file";

const pageSize = 50;
/** The "All terminals" / "All staff" option; sent to the server as no filter. */
const ALL = "all";

function cellText(key: string, value: string | number | null): string {
  if (typeof value === "number" && key.endsWith("Paise")) {
    return formatPaise(value);
  }
  return value === null ? "" : String(value);
}

export function ReportDesk({
  directory,
  businessDate,
  initialExceptions,
  initialRevised,
}: {
  directory: ReportDirectory;
  businessDate: string;
  /** Today's exceptions, read by the page. */
  initialExceptions: { summary: ExceptionSummary | null; error: string | null };
  initialRevised: Awaited<ReturnType<typeof loadRevisedBills>>;
}) {
  const [kind, setKind] = useState<ReportKind>("sales");
  const [from, setFrom] = useState(businessDate);
  const [to, setTo] = useState(businessDate);
  const [terminalId, setTerminalId] = useState<string | null>(null);
  const [staffId, setStaffId] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [report, setReport] = useState<ReportResult | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [exceptions, setExceptions] = useState(initialExceptions);
  const [revised, setRevised] = useState(initialRevised);

  const filters = { kind, from, to, terminalId, staffId };

  async function run(nextOffset: number) {
    setBusy(true);
    const [loaded, loadedExceptions, loadedRevised] = await Promise.all([
      loadReport({ ...filters, offset: nextOffset }),
      loadExceptions({ from, to }),
      loadRevisedBills({ from, to }),
    ]);
    setBusy(false);
    setExceptions(loadedExceptions);
    setRevised(loadedRevised);
    if ("error" in loaded && loaded.error) {
      setMessage(loaded.error);
      return;
    }
    if ("report" in loaded && loaded.report) {
      setReport(loaded.report);
      setOffset(nextOffset);
      setMessage(null);
    }
  }

  const columns = report?.rows[0]
    ? Object.keys(report.rows[0])
        .filter((key) => key !== "id")
        .map((key) => ({
          key,
          header: key,
          renderCell: (row: Record<string, string | number | null>) =>
            cellText(key, row[key] ?? null),
        }))
    : [];
  const tableRows =
    report?.rows.map((row) => ({
      ...row,
      id: String(row.id ?? ""),
    })) ?? [];

  return (
    <VStack gap={3}>
      <SectionCard title="Filters">
        <HStack
          gap={3}
          vAlign="end"
          wrap="wrap"
          width="100%"
          className="report-toolbar"
        >
          <Selector
            label="Report"
            width="100%"
            options={reportKinds.map((value) => ({
              value,
              label: reportKindLabel[value],
            }))}
            value={kind}
            onChange={(value) => {
              if (value && reportKinds.includes(value as ReportKind)) {
                setKind(value as ReportKind);
              }
            }}
          />
          <DateRangeInput
            label="Date range"
            width="100%"
            value={{ start: from as IsoDate, end: to as IsoDate }}
            onChange={(range) => {
              const next = range ?? presetRange("today", businessDate);
              setFrom(next.start);
              setTo(next.end);
            }}
            presets={REPORT_PRESETS.map((preset) => ({
              label: reportPresetLabel[preset],
              getRange: () => presetRange(preset, businessDate),
            }))}
            hasClear={false}
            weekStartsOn="mon"
            description={displayRange({
              start: from as IsoDate,
              end: to as IsoDate,
            })}
          />
          <Selector
            label="Terminal"
            width="100%"
            options={[
              { value: ALL, label: "All terminals" },
              ...directory.terminals.map((terminal) => ({
                value: terminal.id,
                label: terminal.name,
              })),
            ]}
            value={terminalId ?? ALL}
            onChange={(value) =>
              setTerminalId(value && value !== ALL ? value : null)
            }
          />
          <Selector
            label="Staff"
            width="100%"
            options={[
              { value: ALL, label: "All staff" },
              ...directory.staff.map((member) => ({
                value: member.userId,
                label: member.displayName || member.role,
              })),
            ]}
            value={staffId ?? ALL}
            onChange={(value) =>
              setStaffId(value && value !== ALL ? value : null)
            }
          />
          <Button
            label="Run report"
            variant="primary"
            isLoading={busy}
            onClick={() => void run(0)}
          />
        </HStack>
        <HStack gap={2} wrap="wrap">
          <Button
            label="Export CSV"
            variant="secondary"
            isDisabled={busy}
            onClick={() => {
              setBusy(true);
              void exportReportCsv(filters).then((result) => {
                setBusy(false);
                if ("csv" in result && result.csv && result.filename) {
                  void saveText(result.csv, result.filename, "text/csv").then(
                    (saved) => setMessage(saved.error ?? saved.message),
                  );
                  return;
                }
                setMessage("error" in result ? (result.error ?? null) : null);
              });
            }}
          />
          <Button
            label="Export Excel"
            variant="secondary"
            isDisabled={busy}
            onClick={() => {
              setBusy(true);
              void exportReportXlsx(filters).then((result) => {
                setBusy(false);
                if ("base64" in result && result.base64 && result.filename) {
                  void saveFile(
                    new Blob([dataUrlBytes(result.base64)], {
                      type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    }),
                    result.filename,
                  ).then((saved) => setMessage(saved.error ?? saved.message));
                  return;
                }
                setMessage("error" in result ? (result.error ?? null) : null);
              });
            }}
          />
          <Button
            label="Export GST CSV"
            variant="secondary"
            isDisabled={busy}
            onClick={() => {
              setBusy(true);
              void exportGstCsv({ from, to, terminalId, staffId }).then(
                (result) => {
                  setBusy(false);
                  if ("csv" in result && result.csv && result.filename) {
                    void saveText(result.csv, result.filename, "text/csv").then(
                      (saved) => setMessage(saved.error ?? saved.message),
                    );
                    return;
                  }
                  setMessage("error" in result ? (result.error ?? null) : null);
                },
              );
            }}
          />
          <Button
            label="Open bulk bills"
            href="/admin/reports/bills"
            variant="ghost"
          />
        </HStack>
      </SectionCard>
      {message ? <Text>{message}</Text> : null}
      {report ? (
        <SectionCard title={reportKindLabel[kind]}>
          <Text>
            {report.from} to {report.to}. {report.totalCount} rows.
          </Text>
          {report.totals.salesPaise !== undefined ? (
            <Text>Sales {formatPaise(report.totals.salesPaise)}</Text>
          ) : null}
          {report.totals.revenuePaise !== undefined ? (
            <Text>Revenue {formatPaise(report.totals.revenuePaise)}</Text>
          ) : null}
          {report.totals.cogsPaise !== undefined ? (
            <Text>Recipe COGS {formatPaise(report.totals.cogsPaise)}</Text>
          ) : null}
          {report.totals.expensePaise !== undefined ? (
            <Text>Expenses {formatPaise(report.totals.expensePaise)}</Text>
          ) : null}
          {report.totals.profitPaise !== undefined ? (
            <Text>Profit {formatPaise(report.totals.profitPaise)}</Text>
          ) : null}
          {report.totals.purchasePaise !== undefined ? (
            <Text>Purchases {formatPaise(report.totals.purchasePaise)}</Text>
          ) : null}
          {report.totals.wastagePaise !== undefined ? (
            <Text>Wastage {formatPaise(report.totals.wastagePaise)}</Text>
          ) : null}
          {report.totals.valuationPaise !== undefined ? (
            <Text>Valuation {formatPaise(report.totals.valuationPaise)}</Text>
          ) : null}
          {report.assumptions.map((note) => (
            <Text key={note}>{note}</Text>
          ))}
          {columns.length > 0 ? (
            <Table data={tableRows} idKey="id" columns={columns} />
          ) : (
            <Text>No rows in this page.</Text>
          )}
          <Button
            label="Previous page"
            variant="secondary"
            isDisabled={busy || offset === 0}
            onClick={() => void run(Math.max(0, offset - pageSize))}
          />
          <Button
            label="Next page"
            variant="secondary"
            isDisabled={busy || offset + pageSize >= report.totalCount}
            onClick={() => void run(offset + pageSize)}
          />
        </SectionCard>
      ) : null}
      <RevisedBillsCard
        rows={revised.rows}
        flagAfter={revised.flagAfter}
        error={revised.error}
      />
      <ExceptionsCard
        title={
          exceptions.summary
            ? `Exceptions, ${displayRange({
                start: exceptions.summary.from as IsoDate,
                end: exceptions.summary.to as IsoDate,
              })}`
            : "Exceptions"
        }
        rows={exceptions.summary?.rows ?? []}
        error={exceptions.error}
      />
    </VStack>
  );
}
