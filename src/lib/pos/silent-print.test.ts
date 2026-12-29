import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const helper = vi.hoisted(() => ({
  exe: "C:/Program Files/Annamithra POS/annamithra-pos.exe" as string | null,
  chosen: "PSF-307" as string | null,
  kitchen: null as string | null,
  kotOnBillPrinter: false,
  configDir: "C:/till" as string | null,
  reply: '{"ok":true,"printer":"PSF-307","bytes":1,"fellBack":false}',
  calls: [] as { exe: string; args: readonly string[]; input?: Buffer }[],
}));

vi.mock("@/lib/pos/printer-config", () => ({
  printHelperExe: () => helper.exe,
  printerConfigDir: () => helper.configDir,
  listPrinters: async () => [],
  readPrinterSettings: async () => ({
    billPrinter: helper.chosen,
    kotPrinter: helper.kitchen,
    kotOnBillPrinter: helper.kotOnBillPrinter,
    kotCols: 48,
    kotSince: null,
  }),
  runPrintHelper: async (
    exe: string,
    args: readonly string[],
    input?: Buffer,
  ) => {
    helper.calls.push({ exe, args, input });
    return { status: 0, stdout: `${helper.reply}\r\n` };
  },
}));

const { buildEscPosSlip } = await import("@/lib/pos/escpos");
const { printSlip, readHelperReply, testSlipHeading } =
  await import("@/lib/pos/silent-print");
const { PrintFailure, printErrorMessage } =
  await import("@/lib/pos/print-errors");
const { tamilFooterMarker } = await import("@/lib/pos/tamil-text");

const platform = Object.getOwnPropertyDescriptor(process, "platform");

function setPlatform(value: NodeJS.Platform) {
  Object.defineProperty(process, "platform", { value, configurable: true });
}

const slip = [
  "                   ANNAMITHRA                   ",
  "------------------------------------------------",
  "Token No.: 37",
  "Item                   Qty.     Price     Amount",
  "Grand Total                           Rs. 100.00",
  "------------------------------------------------",
  tamilFooterMarker("நன்றி! மீண்டும் வருக!"),
].join("\n");

beforeEach(() => {
  helper.calls = [];
  helper.exe = "C:/Program Files/Annamithra POS/annamithra-pos.exe";
  helper.chosen = "PSF-307";
  helper.kitchen = null;
  helper.kotOnBillPrinter = false;
  helper.configDir = "C:/till";
  helper.reply = '{"ok":true,"printer":"PSF-307","bytes":1,"fellBack":false}';
  setPlatform("win32");
});

afterEach(() => {
  if (platform) {
    Object.defineProperty(process, "platform", platform);
  }
  vi.restoreAllMocks();
});

describe("printSlip through the native helper", () => {
  it("hands the helper exactly the ESC/POS bytes, Tamil raster included", async () => {
    const outcome = await printSlip(slip);
    expect(outcome).toEqual({
      printer: "PSF-307",
      fellBack: false,
      via: "native",
    });
    expect(helper.calls).toHaveLength(1);
    const call = helper.calls[0];
    expect(call?.exe).toBe(helper.exe);
    expect(call?.args).toEqual(["--pos-print-exact", "PSF-307"]);
    const expected = await buildEscPosSlip(slip);
    expect(call?.input?.equals(expected)).toBe(true);
  }, 30_000);

  it("sends bills and KOTs to their own printers", async () => {
    const text = "ANNAMITHRA\nTotal 1.00";
    helper.kotOnBillPrinter = true;
    await printSlip(text, "kot");
    helper.kitchen = "Kitchen";
    await printSlip(text, "kot");
    await printSlip(text, "bill");
    expect(helper.calls.map((call) => call.args)).toEqual([
      // The owner chose to print KOTs on the bill printer.
      ["--pos-print-exact", "PSF-307"],
      // Chosen: that printer exactly, never a fallback.
      ["--pos-print-exact", "Kitchen"],
      ["--pos-print-exact", "PSF-307"],
    ]);
  });

  it("never prints a KOT at the counter unless that was chosen", async () => {
    await expect(printSlip("ANNAMITHRA", "kot")).rejects.toMatchObject({
      code: "NO_KITCHEN_PRINTER",
      message: expect.stringContaining("No kitchen printer is chosen"),
    });
    expect(helper.calls).toHaveLength(0);
    // Without a settings folder there is no choice either: still refused.
    helper.configDir = null;
    await expect(printSlip("ANNAMITHRA", "kot")).rejects.toMatchObject({
      code: "NO_KITCHEN_PRINTER",
    });
    expect(helper.calls).toHaveLength(0);
  });

  it("says when the kitchen printer is not installed", async () => {
    helper.kitchen = "Kitchen";
    helper.reply = '{"ok":false,"code":"PRINTER_MISSING","printer":"Kitchen"}';
    await expect(printSlip("ANNAMITHRA", "kot")).rejects.toMatchObject({
      code: "PRINTER_MISSING",
      message: expect.stringContaining('"Kitchen" is not installed'),
    });
  });

  it("passes no printer name when none is chosen", async () => {
    helper.chosen = null;
    await printSlip("ANNAMITHRA\nTotal 1.00");
    expect(helper.calls[0]?.args).toEqual(["--pos-print"]);
  });

  it("never falls back to the Windows default once a bill printer is chosen", async () => {
    helper.chosen = "Old Printer";
    helper.reply =
      '{"ok":false,"code":"PRINTER_MISSING","printer":"Old Printer"}';
    await expect(printSlip("ANNAMITHRA\nTotal 1.00")).rejects.toMatchObject({
      code: "PRINTER_MISSING",
      message: expect.stringContaining("Choose the bill printer again"),
    });
    expect(helper.calls[0]?.args).toEqual(["--pos-print-exact", "Old Printer"]);
  });

  it("says on a test slip which printer it is", async () => {
    helper.kitchen = "Kitchen printer";
    await printSlip("RULER", "bill", { isTest: true });
    await printSlip("RULER", "kot", { isTest: true });
    const [bill, kitchen] = await Promise.all([
      buildEscPosSlip(`${testSlipHeading("bill", "PSF-307")}\nRULER`),
      buildEscPosSlip(`${testSlipHeading("kot", "Kitchen printer")}\nRULER`),
    ]);
    expect(helper.calls[0]?.input?.equals(bill)).toBe(true);
    expect(helper.calls[1]?.input?.equals(kitchen)).toBe(true);
    expect(testSlipHeading("kot", "Kitchen printer")).toContain(
      "KITCHEN PRINTER TEST",
    );
    expect(testSlipHeading("kot", "Kitchen printer")).toContain(
      "Printer: Kitchen printer",
    );
    expect(testSlipHeading("bill", null)).toContain("Windows default");
  });

  it("refuses off Windows without spawning anything", async () => {
    setPlatform("linux");
    await expect(printSlip("x")).rejects.toMatchObject({ code: "NOT_WINDOWS" });
    expect(helper.calls).toHaveLength(0);
  });
});

describe("helper replies", () => {
  it("maps each failure code to a clear message", () => {
    const cases = [
      ['{"ok":false,"code":"NO_PRINTER"}', "NO_PRINTER", "No bill printer"],
      [
        '{"ok":false,"code":"NOT_ROLL","printer":"Microsoft Print to PDF"}',
        "NOT_ROLL",
        '"Microsoft Print to PDF" is not a receipt printer',
      ],
      [
        '{"ok":false,"code":"SPOOL_FAILED","printer":"PSF-307","step":"WritePrinter","winError":1722}',
        "SPOOL_FAILED",
        'could not be sent to "PSF-307"',
      ],
      ["not json at all", "SPOOL_FAILED", "could not be sent to the printer"],
      ['{"ok":false,"code":"SOMETHING_NEW"}', "SPOOL_FAILED", "then reprint"],
    ] as const;
    vi.spyOn(console, "warn").mockImplementation(() => {});
    for (const [reply, code, text] of cases) {
      let caught: unknown;
      try {
        readHelperReply(reply);
      } catch (error) {
        caught = error;
      }
      expect(caught).toBeInstanceOf(PrintFailure);
      expect((caught as InstanceType<typeof PrintFailure>).code).toBe(code);
      expect((caught as Error).message).toContain(text);
    }
  });

  it("points every failure at Settings or a reprint", () => {
    expect(printErrorMessage("NO_PRINTER")).toContain(
      "Settings > Restaurant > Printer",
    );
    expect(printErrorMessage("NOT_ROLL", "Fax")).toContain(
      "Settings > Restaurant > Printer",
    );
    expect(printErrorMessage("SPOOL_FAILED", "PSF-307")).toContain("reprint");
  });

  it("reads the last line of the helper's output", () => {
    expect(
      readHelperReply('noise\n{"ok":true,"printer":"Kitchen 80","bytes":3}'),
    ).toEqual({ printer: "Kitchen 80", fellBack: false, via: "native" });
  });
});
