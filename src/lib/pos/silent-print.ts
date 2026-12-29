import "server-only";

import { spawn } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { buildEscPosSlip } from "@/lib/pos/escpos";
import {
  PrintFailure,
  isPrintErrorCode,
  type PrintErrorCode,
} from "@/lib/pos/print-errors";
import {
  listPrinters,
  printHelperExe,
  readPrinterSettings,
  runPrintHelper,
} from "@/lib/pos/printer-config";

/**
 * Sends a fixed-width slip to the bill printer as raw ESC/POS. No print
 * dialog. Out-Printer is not used: that path respects A4/Letter page size
 * and wraps a 48-col slip at ~16 characters.
 *
 * On the desktop till the shell's native helper spools the bytes
 * (docs/desktop-printing.md); the PowerShell path is the development
 * fallback. Either way the bytes are exactly buildEscPosSlip's.
 */

export type PrintOutcome = {
  printer: string;
  /** The chosen printer was not installed; the Windows default was used. */
  fellBack: boolean;
  via: "native" | "powershell";
};

/** The first lines of a test slip: which printer this is. */
export function testSlipHeading(
  kind: "bill" | "kot",
  printer: string | null,
): string {
  return [
    kind === "kot" ? "KITCHEN PRINTER TEST" : "BILL PRINTER TEST",
    `Printer: ${printer ?? "Windows default"}`,
  ].join("\n");
}

/**
 * Prints on the printer for this kind of slip. The server picks it; the
 * browser only says what the slip is. A chosen printer is used exactly: once
 * a name is set, nothing falls back to the Windows default. With no kitchen
 * printer chosen a KOT prints at the counter only if the owner said so: it
 * must never come out there by accident.
 */
export async function printSlip(
  text: string,
  kind: "bill" | "kot" = "bill",
  options: { isTest?: boolean } = {},
): Promise<PrintOutcome> {
  if (process.platform !== "win32") {
    throw new PrintFailure("NOT_WINDOWS");
  }
  const settings = await readPrinterSettings();
  if (kind === "kot" && !settings.kotPrinter && !settings.kotOnBillPrinter) {
    throw new PrintFailure("NO_KITCHEN_PRINTER", null, "kot");
  }
  const chosen =
    kind === "kot" && settings.kotPrinter
      ? settings.kotPrinter
      : settings.billPrinter;
  const exact = chosen !== null;
  const bytes = await buildEscPosSlip(
    options.isTest ? `${testSlipHeading(kind, chosen)}\n${text}` : text,
  );
  const exe = printHelperExe();
  if (exact && !exe) {
    const installed = await listPrinters();
    if (!installed.some((printer) => printer.name === chosen)) {
      throw new PrintFailure("PRINTER_MISSING", chosen, kind);
    }
  }
  const outcome = exe
    ? await spoolNative(exe, bytes, chosen, exact, kind)
    : await spoolPowerShell(bytes, chosen, kind);
  if (outcome.fellBack) {
    console.warn(
      `[print] chosen bill printer "${chosen}" is not installed; printed on the Windows default "${outcome.printer}"`,
    );
  }
  return outcome;
}

type HelperReply = {
  ok?: unknown;
  code?: unknown;
  printer?: unknown;
  fellBack?: unknown;
  step?: unknown;
  winError?: unknown;
};

/** Maps the helper's JSON line to an outcome or a PrintFailure. */
export function readHelperReply(
  stdout: string,
  kind: "bill" | "kot" = "bill",
): PrintOutcome {
  let reply: HelperReply;
  try {
    reply = JSON.parse(stdout.trim().split(/\r?\n/).pop() ?? "") as HelperReply;
  } catch {
    throw new PrintFailure("SPOOL_FAILED", null, kind);
  }
  const printer = typeof reply.printer === "string" ? reply.printer : null;
  if (reply.ok === true && printer) {
    return { printer, fellBack: reply.fellBack === true, via: "native" };
  }
  if (reply.code === "SPOOL_FAILED") {
    console.warn(
      `[print] spool failed on "${printer ?? "?"}" at ${String(reply.step ?? "?")} (Windows error ${String(reply.winError ?? "?")})`,
    );
  }
  const code: PrintErrorCode = isPrintErrorCode(reply.code)
    ? reply.code
    : "SPOOL_FAILED";
  throw new PrintFailure(code, printer, kind);
}

async function spoolNative(
  exe: string,
  bytes: Buffer,
  chosen: string | null,
  exact: boolean,
  kind: "bill" | "kot",
): Promise<PrintOutcome> {
  let stdout: string;
  try {
    ({ stdout } = await runPrintHelper(
      exe,
      chosen
        ? [exact ? "--pos-print-exact" : "--pos-print", chosen]
        : ["--pos-print"],
      bytes,
    ));
  } catch {
    throw new PrintFailure("SPOOL_FAILED", chosen, kind);
  }
  return readHelperReply(stdout, kind);
}

async function spoolPowerShell(
  bytes: Buffer,
  chosen: string | null,
  kind: "bill" | "kot",
): Promise<PrintOutcome> {
  const dir = await mkdtemp(path.join(tmpdir(), "pos-bill-"));
  const file = path.join(dir, "bill.bin");
  try {
    await writeFile(file, bytes);
    return await spoolRaw(file, chosen, kind);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

function spoolRaw(
  file: string,
  chosen: string | null,
  kind: "bill" | "kot",
): Promise<PrintOutcome> {
  // Development only: Win32 WritePrinter (RAW) via Add-Type. Blocked under
  // Constrained Language Mode and ~2-4 s per print; the till uses the
  // native helper instead.
  const script = `
$ErrorActionPreference = 'Stop'
$all = @(Get-CimInstance -ClassName Win32_Printer)
$printer = $null
$fellBack = $false
if ($env:POS_PRINTER) {
  $printer = $all | Where-Object { $_.Name -eq $env:POS_PRINTER } | Select-Object -First 1
  if (-not $printer) { [Console]::Out.WriteLine('{"ok":false,"code":"PRINTER_MISSING","printer":' + ($env:POS_PRINTER | ConvertTo-Json) + '}'); exit 5 }
}
if (-not $printer) { $printer = $all | Where-Object { $_.Default -eq $true } | Select-Object -First 1 }
if (-not $printer) { [Console]::Out.WriteLine('{"ok":false,"code":"NO_PRINTER"}'); exit 2 }
$name = $printer.Name
$quoted = ($name | ConvertTo-Json)
if ($printer.PortName -match '^(PORTPROMPT:|nul:|SHRFAX:)$' -or ($name + ' ' + $printer.DriverName) -match 'PDF|XPS|OneNote|Fax') {
  [Console]::Out.WriteLine('{"ok":false,"code":"NOT_ROLL","printer":' + $quoted + '}'); exit 3
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class PosRawPrint {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
  public class DOCINFOA {
    [MarshalAs(UnmanagedType.LPStr)] public string pDocName;
    [MarshalAs(UnmanagedType.LPStr)] public string pOutputFile;
    [MarshalAs(UnmanagedType.LPStr)] public string pDataType;
  }
  [DllImport("winspool.drv", EntryPoint = "OpenPrinterA", SetLastError = true, CharSet = CharSet.Ansi)]
  public static extern bool OpenPrinter([MarshalAs(UnmanagedType.LPStr)] string szPrinter, out IntPtr hPrinter, IntPtr pd);
  [DllImport("winspool.drv", EntryPoint = "ClosePrinter", SetLastError = true)]
  public static extern bool ClosePrinter(IntPtr hPrinter);
  [DllImport("winspool.drv", EntryPoint = "StartDocPrinterA", SetLastError = true, CharSet = CharSet.Ansi)]
  public static extern bool StartDocPrinter(IntPtr hPrinter, Int32 level, [In, MarshalAs(UnmanagedType.LPStruct)] DOCINFOA di);
  [DllImport("winspool.drv", EntryPoint = "EndDocPrinter", SetLastError = true)]
  public static extern bool EndDocPrinter(IntPtr hPrinter);
  [DllImport("winspool.drv", EntryPoint = "StartPagePrinter", SetLastError = true)]
  public static extern bool StartPagePrinter(IntPtr hPrinter);
  [DllImport("winspool.drv", EntryPoint = "EndPagePrinter", SetLastError = true)]
  public static extern bool EndPagePrinter(IntPtr hPrinter);
  [DllImport("winspool.drv", EntryPoint = "WritePrinter", SetLastError = true)]
  public static extern bool WritePrinter(IntPtr hPrinter, IntPtr pBytes, Int32 dwCount, out Int32 dwWritten);
  public static bool SendBytes(string printerName, byte[] bytes) {
    IntPtr hPrinter;
    if (!OpenPrinter(printerName, out hPrinter, IntPtr.Zero)) return false;
    var di = new DOCINFOA();
    di.pDocName = "POS Bill";
    di.pDataType = "RAW";
    try {
      if (!StartDocPrinter(hPrinter, 1, di)) return false;
      try {
        if (!StartPagePrinter(hPrinter)) return false;
        IntPtr p = Marshal.AllocHGlobal(bytes.Length);
        try {
          Marshal.Copy(bytes, 0, p, bytes.Length);
          int written;
          if (!WritePrinter(hPrinter, p, bytes.Length, out written)) return false;
          if (written != bytes.Length) return false;
        } finally {
          Marshal.FreeHGlobal(p);
        }
        EndPagePrinter(hPrinter);
      } finally {
        EndDocPrinter(hPrinter);
      }
      return true;
    } finally {
      ClosePrinter(hPrinter);
    }
  }
}
"@

$bytes = [System.IO.File]::ReadAllBytes($env:POS_BILL_FILE)
if (-not [PosRawPrint]::SendBytes($name, $bytes)) {
  [Console]::Out.WriteLine('{"ok":false,"code":"SPOOL_FAILED","printer":' + $quoted + '}'); exit 4
}
$fb = if ($fellBack) { 'true' } else { 'false' }
[Console]::Out.WriteLine('{"ok":true,"printer":' + $quoted + ',"fellBack":' + $fb + '}')
`;
  return new Promise<PrintOutcome>((resolve, reject) => {
    const child = spawn(
      "powershell.exe",
      ["-NoProfile", "-NonInteractive", "-Command", script],
      {
        env: {
          ...process.env,
          POS_BILL_FILE: file,
          POS_PRINTER: chosen ?? "",
        },
        windowsHide: true,
      },
    );
    let out = "";
    child.stdout.on("data", (chunk: Buffer) => {
      out += chunk.toString();
    });
    child.on("error", () => {
      reject(new PrintFailure("SPOOL_FAILED", chosen, kind));
    });
    child.on("close", () => {
      try {
        resolve({ ...readHelperReply(out, kind), via: "powershell" });
      } catch (error) {
        reject(error);
      }
    });
  });
}
