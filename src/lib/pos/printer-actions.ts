"use server";

import { z } from "zod";

import { requireOwnerArea } from "@/lib/auth/owner-area";
import type { PrinterInfo } from "@/lib/pos/print-errors";
import {
  listPrinters,
  printerConfigDir,
  readPrinterSettings,
  updatePrinterSettings,
} from "@/lib/pos/printer-config";

export type BillPrinterSettings = {
  /** The till can list printers (a Windows server). */
  canList: boolean;
  /** The choice can be saved (the desktop shell gave a settings folder). */
  canChoose: boolean;
  printers: PrinterInfo[];
  /** The saved bill printer, or null for the Windows default. */
  chosen: string | null;
  /** The saved kitchen printer, or null when none is chosen. */
  kitchen: string | null;
  /** The owner chose to print KOTs on the bill printer. */
  kitchenOnBill: boolean;
  /** Characters per line on the kitchen printer. */
  kitchenCols: number;
  /** The Windows default printer's name, if any. */
  defaultName: string | null;
  error: string | null;
};

export async function loadBillPrinterSettings(): Promise<BillPrinterSettings> {
  await requireOwnerArea();
  const canList = process.platform === "win32";
  const canChoose = canList && printerConfigDir() !== null;
  const { billPrinter, kotPrinter, kotOnBillPrinter, kotCols } =
    await readPrinterSettings();
  let printers: PrinterInfo[] = [];
  let error: string | null = null;
  if (canList) {
    try {
      printers = await listPrinters();
    } catch {
      error = "The printer list could not be read from Windows.";
    }
  }
  return {
    canList,
    canChoose,
    printers,
    chosen: billPrinter,
    kitchen: kotPrinter,
    kitchenOnBill: kotPrinter === null && kotOnBillPrinter,
    kitchenCols: kotCols,
    defaultName: printers.find((printer) => printer.isDefault)?.name ?? null,
    error,
  };
}

const choiceSchema = z.string().trim().min(1).max(256).nullable();

/** Why this printer cannot be used, or null. */
async function unusable(name: string): Promise<string | null> {
  const printer = (await listPrinters()).find((item) => item.name === name);
  if (!printer) {
    return `"${name}" is not installed on this PC.`;
  }
  return printer.isRoll
    ? null
    : `"${name}" saves files instead of printing. Choose the 80 mm receipt printer.`;
}

const kitchenSchema = z
  .object({
    printer: choiceSchema,
    /** Said out loud: KOTs print at the counter, on the bill printer. */
    onBillPrinter: z.boolean(),
    cols: z.number().int().min(24).max(64),
  })
  .refine((input) => (input.printer !== null) !== input.onBillPrinter);

/** Saves the kitchen printer, or the choice to use the bill printer. */
export async function saveKitchenPrinter(
  input: unknown,
): Promise<{ error: string | null }> {
  await requireOwnerArea();
  const parsed = kitchenSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a printer and 24 to 64 characters per line." };
  }
  if (process.platform !== "win32" || printerConfigDir() === null) {
    return { error: "The kitchen printer is chosen on the till itself." };
  }
  const problem = parsed.data.printer
    ? await unusable(parsed.data.printer)
    : null;
  if (problem) {
    return { error: problem };
  }
  try {
    await updatePrinterSettings({
      kotPrinter: parsed.data.printer,
      kotOnBillPrinter: parsed.data.onBillPrinter,
      kotCols: parsed.data.cols,
    });
    return { error: null };
  } catch {
    return { error: "The kitchen printer could not be saved." };
  }
}

/** Saves the bill printer by name; null returns to the Windows default. */
export async function saveBillPrinter(
  input: unknown,
): Promise<{ chosen: string | null; error: string | null }> {
  await requireOwnerArea();
  const parsed = choiceSchema.safeParse(input);
  if (!parsed.success) {
    return { chosen: null, error: "Choose a printer from the list." };
  }
  if (process.platform !== "win32" || printerConfigDir() === null) {
    return {
      chosen: null,
      error: "The bill printer is chosen on the till itself.",
    };
  }
  const name = parsed.data;
  if (name !== null) {
    const problem = await unusable(name);
    if (problem) {
      return { chosen: null, error: problem };
    }
  }
  try {
    await updatePrinterSettings({ billPrinter: name });
  } catch {
    return { chosen: null, error: "The printer choice could not be saved." };
  }
  return { chosen: name, error: null };
}
