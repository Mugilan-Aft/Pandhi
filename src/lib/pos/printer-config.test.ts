import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const {
  PRINTER_FILE,
  forTests,
  readBillPrinter,
  readPrinterSettings,
  updatePrinterSettings,
  writeBillPrinter,
} = await import("@/lib/pos/printer-config");
const { isRollPrinter } = await import("@/lib/pos/print-errors");

let dir: string;

beforeEach(async () => {
  dir = await mkdtemp(path.join(tmpdir(), "pos-printer-"));
});

afterEach(async () => {
  await rm(dir, { recursive: true, force: true });
});

describe("bill printer choice", () => {
  it("is saved in the app config folder and read back", async () => {
    expect(await readBillPrinter(dir)).toBeNull();
    await writeBillPrinter("PSF-307", dir);
    expect(await readBillPrinter(dir)).toBe("PSF-307");
    const stored = JSON.parse(
      await readFile(path.join(dir, PRINTER_FILE), "utf8"),
    ) as { billPrinter: string; savedAt: string };
    expect(stored.billPrinter).toBe("PSF-307");
    expect(Number.isNaN(Date.parse(stored.savedAt))).toBe(false);
  });

  it("goes back to the Windows default with null", async () => {
    await writeBillPrinter("PSF-307", dir);
    await writeBillPrinter(null, dir);
    expect(await readBillPrinter(dir)).toBeNull();
  });

  it("is null without a settings folder or with a damaged file", async () => {
    expect(await readBillPrinter(null)).toBeNull();
    await writeBillPrinter("x", dir);
    const { writeFile } = await import("node:fs/promises");
    await writeFile(path.join(dir, PRINTER_FILE), "{broken");
    expect(await readBillPrinter(dir)).toBeNull();
    await expect(writeBillPrinter("x", null)).rejects.toThrow();
  });
});

describe("kitchen printer choice", () => {
  it("is not the bill printer until somebody says so", async () => {
    // A file from before this choice existed.
    await writeBillPrinter("PSF-307", dir);
    expect(await readPrinterSettings(dir)).toMatchObject({
      kotPrinter: null,
      kotOnBillPrinter: false,
    });
    await updatePrinterSettings({ kotOnBillPrinter: true }, dir);
    expect(await readPrinterSettings(dir)).toMatchObject({
      billPrinter: "PSF-307",
      kotOnBillPrinter: true,
    });
  });
});

describe("when Non-AC KOTs began", () => {
  it("is unknown until the new version ran once", async () => {
    await writeBillPrinter("PSF-307", dir);
    expect((await readPrinterSettings(dir)).kotNonAcSince).toBeNull();
    await updatePrinterSettings({ kotNonAcSince: "2026-12-10T10:00:00Z" }, dir);
    expect((await readPrinterSettings(dir)).kotNonAcSince).toBe(
      "2026-12-10T10:00:00Z",
    );
  });
});

describe("printer list", () => {
  it("reads the native helper's list", () => {
    expect(
      forTests.parsePrinters(
        '[{"name":"PSF-307","port":"USB001","driver":"POS80ENG","isDefault":true,"isRoll":true}]',
      ),
    ).toEqual([
      {
        name: "PSF-307",
        port: "USB001",
        driver: "POS80ENG",
        isDefault: true,
        isRoll: true,
      },
    ]);
  });

  it("reads the WMI fallback, one printer or many", () => {
    const one = forTests.parsePrinters(
      '{"Name":"Microsoft Print to PDF","PortName":"PORTPROMPT:","DriverName":"Microsoft Print To PDF","Default":false}',
    );
    expect(one).toEqual([
      {
        name: "Microsoft Print to PDF",
        port: "PORTPROMPT:",
        driver: "Microsoft Print To PDF",
        isDefault: false,
        isRoll: false,
      },
    ]);
    const many = forTests.parsePrinters(
      '[{"Name":"PSF-307","PortName":"USB001","DriverName":"POS80ENG","Default":true},{"Name":"","PortName":"x"}]',
    );
    expect(many.map((p) => [p.name, p.isRoll, p.isDefault])).toEqual([
      ["PSF-307", true, true],
    ]);
  });

  it("classifies like the native helper", () => {
    // Same cases as src-tauri/src/printing.rs tests.
    const cases: [string, string, string, boolean][] = [
      ["PSF-307", "USB001", "POS80ENG", true],
      ["Kitchen 80", "USB002", "POS80ENG", true],
      [
        "Microsoft Print to PDF",
        "PORTPROMPT:",
        "Microsoft Print To PDF",
        false,
      ],
      [
        "Send To OneNote 2013",
        "nul:",
        "Send to Microsoft OneNote 15 Driver",
        false,
      ],
      ["Fax", "SHRFAX:", "Microsoft Shared Fax Driver", false],
      ["Bills", "nul:", "Generic", false],
      ["Office", "IP_10.0.0.9", "HP XPS Class", false],
    ];
    for (const [name, port, driver, roll] of cases) {
      expect(isRollPrinter({ name, port, driver }), name).toBe(roll);
    }
  });
});
