"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { CheckboxInput } from "@astryxdesign/core/CheckboxInput";
import { Grid } from "@astryxdesign/core/Grid";
import { Icon } from "@astryxdesign/core/Icon";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useSyncExternalStore } from "react";
import { createPortal } from "react-dom";

import { SectionCard } from "@/components/staff/section-card";
import { formatPaise } from "@/lib/money/format";
import {
  closeShift,
  openShift,
  recordCashDrop,
  saveShiftChecklists,
} from "@/lib/shifts/actions";
import {
  emptyDenominationCounts,
  parseCashDenominations,
  sumDenominationsPaise,
  type DenominationCounts,
} from "@/lib/shifts/denominations";
import type { ShiftChecklists, ShiftReport } from "@/lib/shifts/schema";

import "./print.css";
import { AppDialog } from "@/components/staff/app-dialog";
import { saveJson } from "@/lib/files/save-file";

function subscribeToPrint() {
  return () => {};
}

const denominationRows = [
  { key: "n500", label: "₹500 notes", paise: 50_000 },
  { key: "n200", label: "₹200 notes", paise: 20_000 },
  { key: "n100", label: "₹100 notes", paise: 10_000 },
  { key: "n50", label: "₹50 notes", paise: 5_000 },
  { key: "n20", label: "₹20 notes", paise: 2_000 },
  { key: "n10", label: "₹10 notes", paise: 1_000 },
] as const;

function ReportLines({ report }: { report: ShiftReport }) {
  const denoms = report.closingDenominations;
  return (
    <VStack gap={1}>
      <Text>
        {report.terminalName}, {report.businessDate}, {report.status}
      </Text>
      <Text>Opening cash {formatPaise(report.openingCashPaise)}</Text>
      <Text>Cash payments {formatPaise(report.cashPaymentsPaise)}</Text>
      {report.paymentMix.map((row) => (
        <Text key={`${row.method}-${row.channelLabel ?? "none"}`}>
          {row.channelLabel ?? row.method} {formatPaise(row.amountPaise)}
        </Text>
      ))}
      <Text>Cash drops {formatPaise(report.cashDropsPaise)}</Text>
      <Text>Cash expenses {formatPaise(report.cashExpensesPaise)}</Text>
      <Text>Expected cash {formatPaise(report.expectedCashPaise)}</Text>
      <Text>
        Counted cash{" "}
        {report.countedCashPaise === null
          ? "Not counted"
          : formatPaise(report.countedCashPaise)}
      </Text>
      {denoms ? (
        <Text type="supporting">
          Notes: ₹500×{denoms.n500}, ₹200×{denoms.n200}, ₹100×{denoms.n100},
          ₹50×
          {denoms.n50}, ₹20×{denoms.n20}, ₹10×{denoms.n10}, Coins{" "}
          {formatPaise(denoms.coinsPaise)}
        </Text>
      ) : null}
      <Text>
        Variance{" "}
        {report.variancePaise === null
          ? "Not closed"
          : formatPaise(report.variancePaise)}
      </Text>
      <Text>Handover {report.handoverNote ?? "None"}</Text>
      {report.openingChecklist.length > 0 ? (
        <Text type="supporting">
          Opening tasks verified:{" "}
          {report.openingChecklist.map((task) => task.label).join("; ")}
        </Text>
      ) : null}
      {report.closingChecklist.length > 0 ? (
        <Text type="supporting">
          Closing tasks verified:{" "}
          {report.closingChecklist.map((task) => task.label).join("; ")}
        </Text>
      ) : null}
    </VStack>
  );
}

export function ShiftDesk({
  terminalId,
  terminalName,
  initial,
  initialChecklists,
  canEditChecklists,
}: {
  terminalId: string | null;
  terminalName: string;
  initial: ShiftReport | null;
  initialChecklists: ShiftChecklists;
  canEditChecklists: boolean;
}) {
  const [report, setReport] = useState<ShiftReport | null>(initial);
  const [checklists, setChecklists] =
    useState<ShiftChecklists>(initialChecklists);
  const [openingCheckedIds, setOpeningCheckedIds] = useState<string[]>([]);
  const [closingCheckedIds, setClosingCheckedIds] = useState<string[]>([]);
  const [opening, setOpening] = useState("0.00");
  const [dropAmount, setDropAmount] = useState("");
  const [dropNote, setDropNote] = useState("");
  const [counts, setCounts] = useState<DenominationCounts>(
    emptyDenominationCounts,
  );
  const [handover, setHandover] = useState("");
  const [editorOpen, setEditorOpen] = useState(false);
  const [draftOpening, setDraftOpening] = useState<string[]>(() =>
    initialChecklists.opening.map((task) => task.label),
  );
  const [draftClosing, setDraftClosing] = useState<string[]>(() =>
    initialChecklists.closing.map((task) => task.label),
  );
  const [newOpeningTask, setNewOpeningTask] = useState("");
  const [newClosingTask, setNewClosingTask] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [isBusy, setIsBusy] = useState(false);
  const isReady = useSyncExternalStore(
    subscribeToPrint,
    () => true,
    () => false,
  );

  const parsedDenominations = parseCashDenominations(counts);
  const countedPaise = parsedDenominations
    ? sumDenominationsPaise(parsedDenominations)
    : null;
  const liveVariancePaise =
    report && countedPaise !== null
      ? countedPaise - report.expectedCashPaise
      : null;

  const allOpeningChecked = checklists.opening.every((task) =>
    openingCheckedIds.includes(task.id),
  );
  const allClosingChecked = checklists.closing.every((task) =>
    closingCheckedIds.includes(task.id),
  );
  const needsHandover = liveVariancePaise === null || liveVariancePaise !== 0;

  async function run(
    work: () => Promise<{ report: ShiftReport | null; error: string | null }>,
  ) {
    setIsBusy(true);
    const result = await work();
    setIsBusy(false);
    setMessage(result.error);
    if (result.report) {
      setReport(result.report);
      if (result.report.status === "open") {
        setClosingCheckedIds([]);
        setCounts(emptyDenominationCounts);
        setHandover("");
      } else {
        setOpeningCheckedIds([]);
      }
    }
  }

  function toggleTask(
    list: string[],
    setList: (next: string[]) => void,
    taskId: string,
    checked: boolean,
  ) {
    setList(
      checked ? [...list, taskId] : list.filter((item) => item !== taskId),
    );
  }

  return (
    <VStack gap={4}>
      <HStack hAlign="between" vAlign="center" width="100%" wrap="wrap" gap={2}>
        <Text>
          {terminalName}. Expected cash is opening cash plus cash payments,
          minus drops and approved cash expenses.
        </Text>
        <HStack gap={2} wrap="wrap">
          {report ? (
            <Button
              label="Print shift report"
              variant="secondary"
              onClick={() => window.print()}
            />
          ) : null}
          {canEditChecklists ? (
            <Button
              label="Edit checklists"
              variant="secondary"
              onClick={() => {
                setDraftOpening(checklists.opening.map((task) => task.label));
                setDraftClosing(checklists.closing.map((task) => task.label));
                setEditorOpen(true);
              }}
            />
          ) : null}
        </HStack>
      </HStack>

      {message ? <Text>{message}</Text> : null}
      {!terminalId ? (
        <Text>Choose a terminal before opening a shift.</Text>
      ) : null}
      {report ? <ReportLines report={report} /> : <Text>No open shift.</Text>}

      {terminalId && report?.status !== "open" ? (
        <SectionCard title="Open shift">
          <TextInput
            label="Opening cash, rupees"
            value={opening}
            onChange={setOpening}
            inputMode="decimal"
          />
          {checklists.opening.length > 0 ? (
            <VStack gap={2}>
              <Text weight="bold">Opening checklist</Text>
              {checklists.opening.map((task) => (
                <CheckboxInput
                  key={task.id}
                  label={task.label}
                  value={openingCheckedIds.includes(task.id)}
                  onChange={(checked) =>
                    toggleTask(
                      openingCheckedIds,
                      setOpeningCheckedIds,
                      task.id,
                      checked,
                    )
                  }
                />
              ))}
            </VStack>
          ) : null}
          <Button
            label="Open shift"
            variant="primary"
            isDisabled={isBusy || !allOpeningChecked}
            onClick={() => {
              void run(() =>
                openShift({
                  terminalId,
                  openingRupees: opening,
                  checkedIds: openingCheckedIds,
                }),
              );
            }}
          />
        </SectionCard>
      ) : null}

      {report?.status === "open" ? (
        <SectionCard title="Cash and closing">
          <TextInput
            label="Amount removed, rupees"
            value={dropAmount}
            onChange={setDropAmount}
            inputMode="decimal"
          />
          <TextInput
            label="Drop note"
            value={dropNote}
            onChange={setDropNote}
            isOptional
          />
          <Button
            label="Record drop"
            variant="secondary"
            isDisabled={isBusy}
            onClick={() => {
              void run(() =>
                recordCashDrop({
                  shiftId: report.shiftId,
                  amountRupees: dropAmount,
                  note: dropNote,
                }),
              );
            }}
          />

          {checklists.closing.length > 0 ? (
            <VStack gap={2}>
              <Text weight="bold">Closing checklist</Text>
              {checklists.closing.map((task) => (
                <CheckboxInput
                  key={task.id}
                  label={task.label}
                  value={closingCheckedIds.includes(task.id)}
                  onChange={(checked) =>
                    toggleTask(
                      closingCheckedIds,
                      setClosingCheckedIds,
                      task.id,
                      checked,
                    )
                  }
                />
              ))}
            </VStack>
          ) : null}

          <Text weight="bold">Cash count by denomination</Text>
          <Grid columns={{ minWidth: 160, max: 4 }} gap={2}>
            {denominationRows.map((row) => {
              const qty = parsedDenominations
                ? parsedDenominations[row.key]
                : 0;
              return (
                <TextInput
                  key={row.key}
                  label={row.label}
                  value={counts[row.key]}
                  onChange={(value) =>
                    setCounts((current) => ({ ...current, [row.key]: value }))
                  }
                  inputMode="numeric"
                  description={formatPaise(qty * row.paise)}
                />
              );
            })}
            <TextInput
              label="Coins, rupees"
              value={counts.coins}
              onChange={(value) =>
                setCounts((current) => ({ ...current, coins: value }))
              }
              inputMode="decimal"
              description={
                parsedDenominations
                  ? formatPaise(parsedDenominations.coinsPaise)
                  : "Invalid amount"
              }
            />
          </Grid>

          <HStack gap={2} vAlign="center" wrap="wrap">
            <Badge
              label={`Counted ${countedPaise === null ? "Invalid" : formatPaise(countedPaise)}`}
              variant="info"
              icon={<Icon icon="info" size="sm" aria-hidden />}
            />
            <Badge
              label={`Expected ${formatPaise(report.expectedCashPaise)}`}
              variant="neutral"
              icon={<Icon icon="clock" size="sm" aria-hidden />}
            />
          </HStack>

          {liveVariancePaise === null ? (
            <Banner
              status="error"
              title="Enter whole numbers for note counts and a valid rupee amount for coins."
              collapsible={false}
            />
          ) : liveVariancePaise === 0 ? (
            <Banner
              status="success"
              title="Variance ₹0.00 (exact match)"
              collapsible={false}
            />
          ) : (
            <Banner
              status="warning"
              title={`Variance ${formatPaise(liveVariancePaise)} (${liveVariancePaise < 0 ? "short" : "over"}) — handover note required`}
              collapsible={false}
            />
          )}

          <TextInput
            label="Handover note"
            value={handover}
            onChange={setHandover}
            isRequired={needsHandover}
            isOptional={!needsHandover}
            description={
              needsHandover
                ? "Required when variance is not zero."
                : "Optional when cash matches expected."
            }
          />
          <Button
            label="Close shift"
            variant="primary"
            isDisabled={
              isBusy ||
              !allClosingChecked ||
              !parsedDenominations ||
              (needsHandover && handover.trim().length === 0)
            }
            onClick={() => {
              if (!parsedDenominations) {
                return;
              }
              void run(() =>
                closeShift({
                  shiftId: report.shiftId,
                  denominations: parsedDenominations,
                  handoverNote: handover,
                  checkedIds: closingCheckedIds,
                }),
              );
            }}
          />
        </SectionCard>
      ) : null}

      {report?.status === "closed" ? (
        <HStack gap={2} wrap="wrap">
          <Button
            label="Print shift report"
            variant="primary"
            onClick={() => window.print()}
          />
          <Button
            label="Download report"
            variant="secondary"
            onClick={() => {
              void saveJson(report, `shift-${report.businessDate}.json`).then(
                (saved) => setMessage(saved.error ?? saved.message),
              );
            }}
          />
        </HStack>
      ) : null}

      {canEditChecklists ? (
        <AppDialog
          isOpen={editorOpen}
          onOpenChange={setEditorOpen}
          width={520}
          title="Shift checklist templates"
          footer={
            <>
              <Button label="Cancel" onClick={() => setEditorOpen(false)} />
              <Button
                label="Save checklists"
                variant="primary"
                isDisabled={isBusy}
                onClick={() => {
                  setIsBusy(true);
                  void saveShiftChecklists({
                    opening: draftOpening
                      .map((label) => label.trim())
                      .filter((label) => label !== ""),
                    closing: draftClosing
                      .map((label) => label.trim())
                      .filter((label) => label !== ""),
                  }).then((result) => {
                    setIsBusy(false);
                    if (result.error || !result.checklists) {
                      setMessage(result.error ?? "Checklists were not saved.");
                      return;
                    }
                    setChecklists(result.checklists);
                    setOpeningCheckedIds([]);
                    setClosingCheckedIds([]);
                    setEditorOpen(false);
                    setMessage("Shift checklists updated.");
                  });
                }}
              />
            </>
          }
        >
          <VStack gap={3}>
            <Text weight="bold">Opening tasks</Text>
            {draftOpening.map((label, index) => (
              <HStack key={`open-${index}`} gap={2} vAlign="end">
                <TextInput
                  label={`Opening task ${index + 1}`}
                  value={label}
                  onChange={(value) =>
                    setDraftOpening((current) =>
                      current.map((entry, idx) =>
                        idx === index ? value : entry,
                      ),
                    )
                  }
                />
                <Button
                  label="Remove"
                  variant="secondary"
                  size="sm"
                  onClick={() =>
                    setDraftOpening((current) =>
                      current.filter((_, idx) => idx !== index),
                    )
                  }
                />
              </HStack>
            ))}
            <HStack gap={2} vAlign="end">
              <TextInput
                label="Add opening task"
                value={newOpeningTask}
                onChange={setNewOpeningTask}
              />
              <Button
                label="Add"
                variant="secondary"
                size="sm"
                isDisabled={newOpeningTask.trim() === ""}
                onClick={() => {
                  setDraftOpening((current) => [
                    ...current,
                    newOpeningTask.trim(),
                  ]);
                  setNewOpeningTask("");
                }}
              />
            </HStack>

            <Text weight="bold">Closing tasks</Text>
            {draftClosing.map((label, index) => (
              <HStack key={`close-${index}`} gap={2} vAlign="end">
                <TextInput
                  label={`Closing task ${index + 1}`}
                  value={label}
                  onChange={(value) =>
                    setDraftClosing((current) =>
                      current.map((entry, idx) =>
                        idx === index ? value : entry,
                      ),
                    )
                  }
                />
                <Button
                  label="Remove"
                  variant="secondary"
                  size="sm"
                  onClick={() =>
                    setDraftClosing((current) =>
                      current.filter((_, idx) => idx !== index),
                    )
                  }
                />
              </HStack>
            ))}
            <HStack gap={2} vAlign="end">
              <TextInput
                label="Add closing task"
                value={newClosingTask}
                onChange={setNewClosingTask}
              />
              <Button
                label="Add"
                variant="secondary"
                size="sm"
                isDisabled={newClosingTask.trim() === ""}
                onClick={() => {
                  setDraftClosing((current) => [
                    ...current,
                    newClosingTask.trim(),
                  ]);
                  setNewClosingTask("");
                }}
              />
            </HStack>
          </VStack>
        </AppDialog>
      ) : null}

      {isReady && report
        ? createPortal(
            <VStack className="shift-print-root" gap={2}>
              <Heading level={2}>Shift report</Heading>
              <ReportLines report={report} />
            </VStack>,
            window.document.body,
          )
        : null}
    </VStack>
  );
}
