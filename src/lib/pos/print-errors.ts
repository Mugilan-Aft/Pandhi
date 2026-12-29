/**
 * Print failures the till can name (docs/desktop-printing.md). The spooler
 * cannot tell an unplugged USB roll printer from a working one, so "sent"
 * is the best success the till can report; these are what it can detect.
 */
export type PrintErrorCode =
  | "NO_PRINTER"
  | "PRINTER_MISSING"
  | "NO_KITCHEN_PRINTER"
  | "NOT_ROLL"
  | "SPOOL_FAILED"
  | "NOT_WINDOWS"
  | "BAD_INPUT";

const SETTINGS = "Settings > Restaurant > Printer";

export function printErrorMessage(
  code: PrintErrorCode,
  printer?: string | null,
  kind: "bill" | "kot" = "bill",
): string {
  const slip = kind === "kot" ? "KOT" : "bill";
  const named = printer ? `"${printer}"` : "The printer";
  switch (code) {
    case "NO_PRINTER":
      return `No bill printer is set up. Choose the 80 mm printer in ${SETTINGS}.`;
    case "NO_KITCHEN_PRINTER":
      return `No kitchen printer is chosen on this PC. Choose it in ${SETTINGS}.`;
    case "PRINTER_MISSING":
      return `${named} is not installed on this PC. Choose the ${kind === "kot" ? "kitchen" : "bill"} printer again in ${SETTINGS}.`;
    case "NOT_ROLL":
      return `${named} is not a receipt printer (it saves files). Choose the 80 mm printer in ${SETTINGS}.`;
    case "SPOOL_FAILED":
      return `The ${slip} could not be sent to ${printer ? `"${printer}"` : "the printer"}. Check that it is switched on and connected, then reprint.`;
    case "NOT_WINDOWS":
      return "The bill printer can only be reached from the Windows till.";
    case "BAD_INPUT":
      return "The bill was not ready to print.";
  }
}

export class PrintFailure extends Error {
  readonly code: PrintErrorCode;
  readonly printer: string | null;

  constructor(
    code: PrintErrorCode,
    printer: string | null = null,
    kind: "bill" | "kot" = "bill",
  ) {
    super(printErrorMessage(code, printer, kind));
    this.name = "PrintFailure";
    this.code = code;
    this.printer = printer;
  }
}

const CODES = new Set<PrintErrorCode>([
  "NO_PRINTER",
  "PRINTER_MISSING",
  "NO_KITCHEN_PRINTER",
  "NOT_ROLL",
  "SPOOL_FAILED",
  "NOT_WINDOWS",
  "BAD_INPUT",
]);

export function isPrintErrorCode(value: unknown): value is PrintErrorCode {
  return typeof value === "string" && CODES.has(value as PrintErrorCode);
}

export type PrinterInfo = {
  name: string;
  port: string;
  driver: string;
  isDefault: boolean;
  isRoll: boolean;
};

const VIRTUAL_PORTS = new Set(["portprompt:", "nul:", "shrfax:"]);
const VIRTUAL_NAME = /pdf|xps|onenote|fax/i;

/**
 * Same rule as src-tauri/src/printing.rs `is_roll_printer`; used only for
 * the development fallback, which has no native helper.
 */
export function isRollPrinter(
  printer: Pick<PrinterInfo, "name" | "port" | "driver">,
): boolean {
  if (VIRTUAL_PORTS.has(printer.port.trim().toLowerCase())) {
    return false;
  }
  return !VIRTUAL_NAME.test(`${printer.name} ${printer.driver}`);
}
