import "server-only";

import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import path from "node:path";

import { replaceFile } from "@/lib/files/replace-file";
import { isRollPrinter, type PrinterInfo } from "@/lib/pos/print-errors";

/**
 * The till's bill printer choice and printer list. The choice belongs to
 * the PC, not the restaurant, so it lives in the app config folder the
 * desktop shell passes as POS_CONFIG_DIR, not in the database.
 */

export const PRINTER_FILE = "printer.json";

export function printerConfigDir(): string | null {
  return process.env.POS_CONFIG_DIR?.trim() || null;
}

/** The desktop shell's .exe, whose `--pos-print` helper spools natively. */
export function printHelperExe(): string | null {
  return process.env.POS_SHELL_EXE?.trim() || null;
}

export type PrinterSettingsFile = {
  /** Null uses the Windows default printer. */
  billPrinter: string | null;
  /** Null until chosen. KOTs never go to the bill printer by themselves. */
  kotPrinter: string | null;
  /** The owner chose to print KOTs on the bill printer. */
  kotOnBillPrinter: boolean;
  /** Characters per line on the kitchen printer. */
  kotCols: number;
  /** When kitchen printing was first used; older tickets never print. */
  kotSince: string | null;
  /** When Non-AC orders began to print a KOT; older ones never print. */
  kotNonAcSince: string | null;
};

export async function readPrinterSettings(
  dir: string | null = printerConfigDir(),
): Promise<PrinterSettingsFile> {
  let data: Record<string, unknown> = {};
  if (dir) {
    try {
      const parsed: unknown = JSON.parse(
        await readFile(path.join(dir, PRINTER_FILE), "utf8"),
      );
      if (parsed && typeof parsed === "object") {
        data = parsed as Record<string, unknown>;
      }
    } catch {
      // Missing or damaged: the defaults below.
    }
  }
  const text = (value: unknown) =>
    typeof value === "string" && value.trim() ? value.trim() : null;
  const cols = Number(data.kotCols);
  return {
    billPrinter: text(data.billPrinter),
    kotPrinter: text(data.kotPrinter),
    kotOnBillPrinter: data.kotOnBillPrinter === true,
    kotCols: Number.isInteger(cols) && cols >= 24 && cols <= 64 ? cols : 48,
    kotSince: text(data.kotSince),
    kotNonAcSince: text(data.kotNonAcSince),
  };
}

/** Changes some settings and keeps the rest. */
export async function updatePrinterSettings(
  patch: Partial<PrinterSettingsFile>,
  dir: string | null = printerConfigDir(),
): Promise<PrinterSettingsFile> {
  if (!dir) {
    throw new Error("No settings folder: the printer is chosen on the till.");
  }
  const next = { ...(await readPrinterSettings(dir)), ...patch };
  await replaceFile(
    path.join(dir, PRINTER_FILE),
    `${JSON.stringify({ ...next, savedAt: new Date().toISOString() }, null, 2)}\n`,
  );
  return next;
}

export async function readBillPrinter(
  dir: string | null = printerConfigDir(),
): Promise<string | null> {
  return (await readPrinterSettings(dir)).billPrinter;
}

/** Saves the choice; null goes back to the Windows default printer. */
export async function writeBillPrinter(
  name: string | null,
  dir: string | null = printerConfigDir(),
): Promise<void> {
  await updatePrinterSettings({ billPrinter: name }, dir);
}

export type HelperResult = { status: number | null; stdout: string };

/** Runs the shell's helper with optional stdin; never through a shell. */
export function runPrintHelper(
  exe: string,
  args: readonly string[],
  input?: Buffer,
  timeoutMs = 20_000,
): Promise<HelperResult> {
  return new Promise((resolve, reject) => {
    const child = spawn(exe, [...args], {
      windowsHide: true,
      stdio: ["pipe", "pipe", "ignore"],
    });
    let stdout = "";
    const timer = setTimeout(() => {
      child.kill();
      reject(new Error("print helper timed out"));
    }, timeoutMs);
    child.stdout.on("data", (chunk: Buffer) => {
      stdout += chunk.toString("utf8");
    });
    child.on("error", (error) => {
      clearTimeout(timer);
      reject(error);
    });
    child.on("close", (status) => {
      clearTimeout(timer);
      resolve({ status, stdout });
    });
    child.stdin.on("error", () => {});
    child.stdin.end(input ?? Buffer.alloc(0));
  });
}

function parsePrinters(text: string): PrinterInfo[] {
  const data: unknown = JSON.parse(text);
  const list = Array.isArray(data) ? data : data ? [data] : [];
  return list.flatMap((item: unknown) => {
    const record = (item ?? {}) as Record<string, unknown>;
    const name = String(record.name ?? record.Name ?? "");
    if (!name) {
      return [];
    }
    const port = String(record.port ?? record.PortName ?? "");
    const driver = String(record.driver ?? record.DriverName ?? "");
    return [
      {
        name,
        port,
        driver,
        isDefault: Boolean(record.isDefault ?? record.Default),
        isRoll:
          typeof record.isRoll === "boolean"
            ? record.isRoll
            : isRollPrinter({ name, port, driver }),
      },
    ];
  });
}

/** Installed printers: from the native helper, else (development) WMI. */
export async function listPrinters(): Promise<PrinterInfo[]> {
  if (process.platform !== "win32") {
    return [];
  }
  const exe = printHelperExe();
  if (exe) {
    const result = await runPrintHelper(exe, ["--pos-printers"]);
    return parsePrinters(result.stdout.trim() || "[]");
  }
  const result = await runPrintHelper("powershell.exe", [
    "-NoProfile",
    "-NonInteractive",
    "-Command",
    "Get-CimInstance Win32_Printer | Select-Object Name, PortName, DriverName, Default | ConvertTo-Json -Compress",
  ]);
  return parsePrinters(result.stdout.trim() || "[]");
}

export const forTests = { parsePrinters };
