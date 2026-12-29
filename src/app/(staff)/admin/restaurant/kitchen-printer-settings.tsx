"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { NumberInput } from "@astryxdesign/core/NumberInput";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useState, useTransition } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { PRINT_PAPER, requestPrint } from "@/lib/pos/print-bridge";
import {
  saveKitchenPrinter,
  type BillPrinterSettings,
} from "@/lib/pos/printer-actions";
import { printerWarnings } from "@/lib/pos/printer-warnings";
import { formatPrinterTestSlip } from "@/lib/pos/receipt-slip";

const SAME = "__bill_printer__";

/** What the picker shows: a printer, the bill printer, or nothing yet. */
function savedChoice(printers: BillPrinterSettings): string | null {
  return printers.kitchen ?? (printers.kitchenOnBill ? SAME : null);
}

/** Settings > Kitchen printer: where KOTs print. Kept on this PC. */
export function KitchenPrinterSettings({
  printers,
}: {
  printers: BillPrinterSettings;
}) {
  const [saved, setSaved] = useState({
    choice: savedChoice(printers),
    cols: printers.kitchenCols,
  });
  const [choice, setChoice] = useState(saved.choice);
  const [cols, setCols] = useState(printers.kitchenCols);
  const [result, setResult] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);
  const [isBusy, start] = useTransition();
  const billPrinter = printers.chosen ?? printers.defaultName;
  const isChanged = choice !== saved.choice || cols !== saved.cols;
  const isMissing =
    saved.choice !== null &&
    saved.choice !== SAME &&
    !printers.printers.some((item) => item.name === saved.choice);
  const warnings = printerWarnings({
    bill: printers.chosen,
    defaultName: printers.defaultName,
    kitchen: choice === SAME ? null : choice,
    kitchenOnBill: choice === SAME,
    installed: printers.printers.map((item) => item.name),
  });

  function save() {
    start(async () => {
      const { error } = await saveKitchenPrinter({
        printer: choice === SAME ? null : choice,
        onBillPrinter: choice === SAME,
        cols,
      });
      if (error) {
        setResult({ status: "error", message: error });
        return;
      }
      setSaved({ choice, cols });
      setResult({
        status: "success",
        message:
          choice === SAME
            ? "KOTs now print on the bill printer, at the counter."
            : `KOTs now print on "${choice}". Use Test kitchen printer to check it.`,
      });
    });
  }

  function test() {
    start(async () => {
      const printed = await requestPrint({
        kind: "test-kot",
        paper: PRINT_PAPER,
        text: formatPrinterTestSlip(saved.cols),
      });
      setResult(
        printed.error
          ? { status: "error", message: printed.error }
          : {
              status: "success",
              message:
                saved.choice === SAME
                  ? "Test sent to the bill printer."
                  : `Test sent to "${saved.choice}". Check that it came out in the kitchen.`,
            },
      );
    });
  }

  return (
    <SectionCard title="Kitchen printer">
      <VStack gap={3}>
        <Text>
          Takeaway, AC and Non-AC orders print a KOT here when the order is
          placed. Bills stay on the bill printer. Until you choose, KOTs wait
          and the till asks before it prints one at the counter.
        </Text>
        <Selector
          label="Kitchen printer"
          description="Kept on this PC. Add a WiFi printer to Windows by its IP address first."
          options={[
            {
              value: SAME,
              label: `Bill printer, at the counter${billPrinter ? ` (${billPrinter})` : ""}`,
            },
            ...printers.printers.map((item) => ({
              value: item.name,
              label: item.name,
              description: item.isRoll
                ? item.port
                : "Saves files: not a receipt printer",
              disabled: !item.isRoll,
            })),
          ]}
          placeholder="Not chosen yet"
          value={choice ?? undefined}
          onChange={(value) => setChoice(value ?? null)}
          isDisabled={isBusy}
          status={
            isMissing
              ? {
                  type: "error",
                  message: `"${saved.choice}" is not installed. KOTs cannot print until you choose again.`,
                }
              : choice === SAME
                ? {
                    type: "warning",
                    message:
                      "KOTs will print at the counter, not in the kitchen.",
                  }
                : undefined
          }
        />
        {warnings.map((warning) => (
          <Banner
            key={warning}
            status="warning"
            title={warning}
            collapsible={false}
          />
        ))}
        <NumberInput
          label="Characters per line (kitchen)"
          description="48 for an 80 mm roll, 32 for a 58 mm roll."
          value={cols}
          min={24}
          max={64}
          isIntegerOnly
          hasNumberSteppers
          onChange={setCols}
        />
        {result ? (
          <Banner
            status={result.status}
            title={result.message}
            collapsible={false}
          />
        ) : null}
        <HStack gap={2} wrap="wrap">
          <Button
            label="Save kitchen printer"
            variant="secondary"
            isDisabled={isBusy || !isChanged || choice === null}
            onClick={save}
          />
          <Button
            label="Test kitchen printer"
            variant="primary"
            isDisabled={isBusy || isChanged || choice === null}
            onClick={test}
          />
        </HStack>
      </VStack>
    </SectionCard>
  );
}
