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
  saveBillPrinter,
  type BillPrinterSettings,
} from "@/lib/pos/printer-actions";
import {
  NO_KITCHEN_PRINTER_WARNING,
  printerWarnings,
} from "@/lib/pos/printer-warnings";
import { RECEIPT_COLS_80, formatPrinterTestSlip } from "@/lib/pos/receipt-slip";
import { savePrinterSettings } from "@/lib/restaurant/actions";
import type { PrinterSettings } from "@/lib/restaurant/schema";

const DEFAULT_CHOICE = "__windows_default__";

/**
 * Settings > Printer: choose the till's bill printer (kept on this PC), send
 * a ruler + sample bill to it so staff can count characters per line, then
 * save that count.
 */
export function PrinterSettingsCard({
  initial,
  printers,
}: {
  initial: PrinterSettings;
  printers: BillPrinterSettings;
}) {
  const [cols, setCols] = useState(initial.receiptCols);
  const [chosen, setChosen] = useState<string | null>(printers.chosen);
  const [savedChoice, setSavedChoice] = useState<string | null>(
    printers.chosen,
  );
  const [isSavingPrinter, startSavingPrinter] = useTransition();
  const installed = new Set(printers.printers.map((printer) => printer.name));
  const savedMissing = savedChoice !== null && !installed.has(savedChoice);
  const printerOptions = [
    {
      value: DEFAULT_CHOICE,
      label: printers.defaultName
        ? `Windows default (${printers.defaultName})`
        : "Windows default (none set)",
    },
    ...printers.printers.map((printer) => ({
      value: printer.name,
      label: printer.name,
      description: printer.isRoll
        ? `${printer.port}${printer.isDefault ? " · Windows default" : ""}`
        : "Saves files: not a receipt printer",
      disabled: !printer.isRoll,
    })),
  ];
  const printerTarget = savedChoice ?? printers.defaultName ?? "the printer";
  // The kitchen card warns about a missing kitchen printer itself.
  const warnings = printerWarnings({
    bill: chosen,
    defaultName: printers.defaultName,
    kitchen: printers.kitchen,
    kitchenOnBill: printers.kitchenOnBill,
    installed: printers.printers.map((printer) => printer.name),
  }).filter((warning) => warning !== NO_KITCHEN_PRINTER_WARNING);

  function savePrinter() {
    startSavingPrinter(async () => {
      setResult(null);
      const saved = await saveBillPrinter(chosen);
      if (saved.error) {
        setResult({ status: "error", message: saved.error });
        return;
      }
      setSavedChoice(saved.chosen);
      setResult({
        status: "success",
        message: saved.chosen
          ? `Bills now print on "${saved.chosen}". Use Test bill printer to check it.`
          : "Bills now print on the Windows default printer.",
      });
    });
  }
  const [result, setResult] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);
  const [isPrinting, startPrint] = useTransition();
  const [isSaving, startSaving] = useTransition();

  function printTest() {
    startPrint(async () => {
      setResult(null);
      const printed = await requestPrint({
        kind: "test",
        paper: PRINT_PAPER,
        text: formatPrinterTestSlip(cols),
      });
      if (printed.error) {
        setResult({ status: "error", message: printed.error });
        return;
      }
      setResult({
        status: "success",
        message: `Test sent to ${printerTarget === "the printer" ? printerTarget : `"${printerTarget}"`}. Count how many digits of the ruler fit on one line, then save that number (typical ${RECEIPT_COLS_80} for 80 mm).`,
      });
    });
  }

  function save() {
    startSaving(async () => {
      setResult(null);
      const saved = await savePrinterSettings({ receiptCols: cols });
      if (saved.error || !saved.settings) {
        setResult({
          status: "error",
          message: saved.error ?? "The printer settings were not saved.",
        });
        return;
      }
      setCols(saved.settings.receiptCols);
      setResult({
        status: "success",
        message: `Saved ${saved.settings.receiptCols} characters per line.`,
      });
    });
  }

  return (
    <SectionCard title="Printer">
      <VStack gap={3}>
        <Text>
          Bills print on the printer chosen here, or on the Windows default
          printer while none is chosen. Use Test bill printer, count the digits
          on the first line of the ruler, then save that number.
        </Text>
        {printers.canList ? (
          <Selector
            label="Bill printer"
            description={
              printers.canChoose
                ? "Kept on this PC. Printers that save files (PDF, XPS, OneNote, Fax) cannot be chosen."
                : "Choose the bill printer on the till itself; this computer only shows its printers."
            }
            options={printerOptions}
            value={chosen ?? DEFAULT_CHOICE}
            onChange={(value) =>
              setChosen(value && value !== DEFAULT_CHOICE ? value : null)
            }
            isDisabled={!printers.canChoose || isSavingPrinter}
            hasSearch={printerOptions.length > 8}
            status={
              savedMissing
                ? {
                    type: "warning",
                    message: `Saved printer "${savedChoice}" is not installed. Bills cannot print until you choose again.`,
                  }
                : undefined
            }
          />
        ) : (
          <Text>
            Printers are listed on the Windows till. This server cannot reach a
            printer.
          </Text>
        )}
        {warnings.map((warning) => (
          <Banner
            key={warning}
            status="warning"
            title={warning}
            collapsible={false}
          />
        ))}
        {printers.error ? (
          <Banner status="error" title={printers.error} collapsible={false} />
        ) : null}
        <NumberInput
          label="Characters per line"
          description={`24–64. Default ${RECEIPT_COLS_80} for an 80 mm Font A roll; try 32 for a 58 mm roll.`}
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
        <HStack gap={2}>
          {printers.canChoose ? (
            <Button
              label={isSavingPrinter ? "Saving…" : "Save printer"}
              variant="secondary"
              isDisabled={
                isPrinting ||
                isSaving ||
                isSavingPrinter ||
                chosen === savedChoice
              }
              onClick={savePrinter}
            />
          ) : null}
          <Button
            label={isPrinting ? "Sending…" : "Test bill printer"}
            variant="primary"
            isDisabled={isPrinting || isSaving || isSavingPrinter}
            onClick={printTest}
          />
          <Button
            label={isSaving ? "Saving…" : "Save characters per line"}
            variant="secondary"
            isDisabled={isPrinting || isSaving}
            onClick={save}
          />
        </HStack>
      </VStack>
    </SectionCard>
  );
}
