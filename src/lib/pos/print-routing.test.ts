import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

/**
 * The real KOT queue and the real printSlip, with a fake spooler that
 * records which printer each slip reached. KOTs must reach only the kitchen
 * printer, bills only the bill printer.
 */
const spooler = vi.hoisted(() => ({
  jobs: [] as { printer: string; kind: "bill" | "kot"; text: string }[],
  kind: "bill" as "bill" | "kot",
}));

vi.mock("@/lib/pos/printer-config", () => ({
  printHelperExe: () => "C:/Program Files/Annamithra POS/annamithra-pos.exe",
  printerConfigDir: () => "C:/till",
  listPrinters: async () => [],
  readPrinterSettings: async () => ({
    billPrinter: "Bill printer",
    kotPrinter: "Kitchen printer",
    kotOnBillPrinter: false,
    kotCols: 48,
    kotSince: null,
    kotNonAcSince: null,
  }),
  runPrintHelper: async (
    _exe: string,
    args: readonly string[],
    input?: Buffer,
  ) => {
    const printer = args[1] ?? "Windows default";
    spooler.jobs.push({
      printer,
      kind: spooler.kind,
      text: input?.toString("latin1") ?? "",
    });
    return {
      status: 0,
      stdout: JSON.stringify({ ok: true, printer, fellBack: false }),
    };
  },
}));

const { printSlip } = await import("@/lib/pos/silent-print");
const { createKotQueue, emptyJournal } = await import("@/lib/pos/kot-queue");
type KitchenTicket = import("@/lib/pos/kot-queue").KitchenTicket;
type KotJournal = import("@/lib/pos/kot-queue").KotJournal;

const NOW = Date.parse("2026-12-09T12:00:00Z");

function ticket(no: number, extra: Partial<KitchenTicket> = {}): KitchenTicket {
  return {
    createdAt: new Date(NOW - 5000).toISOString(),
    orderType: "dine_in",
    serviceArea: "non_ac",
    status: "open",
    replacesBillId: null,
    slip: {
      kotId: `kot-${no}`,
      kotNo: no,
      printedAt: null,
      stationName: "Kitchen",
      restaurantName: "Annamithra",
      billNo: `TC/${no}`,
      tableName: null,
      roomName: "Non-AC",
      note: null,
      lines: [
        {
          id: `line-${no}`,
          qty: 1,
          itemName: `Dosa ${no}`,
          variantName: "",
          note: null,
        },
      ],
    },
    ...extra,
  };
}

let tickets: KitchenTicket[];
let journal: KotJournal;

/** As the till builds it (kot-service.ts), but on the fake spooler. */
const queue = () =>
  createKotQueue({
    now: () => NOW,
    settings: async () => ({
      printer: "Kitchen printer",
      isChosen: true,
      cols: 48,
      since: NOW - 3_600_000,
      nonAcSince: NOW - 3_600_000,
    }),
    load: async () => ({ enabled: true, tickets: structuredClone(tickets) }),
    reachable: async () => true,
    print: async (text, target) => {
      spooler.kind = target === "kitchen" ? "kot" : "bill";
      await printSlip(text, target === "kitchen" ? "kot" : "bill");
    },
    mark: async (id) => {
      const row = tickets.find((item) => item.slip.kotId === id);
      if (row) {
        row.slip.printedAt = "now";
      }
    },
    readJournal: async () => structuredClone(journal),
    writeJournal: async (next) => {
      journal = structuredClone(next);
    },
  });

async function printBill(text: string) {
  spooler.kind = "bill";
  await printSlip(text, "bill");
}

const where = () => spooler.jobs.map(({ printer, kind }) => [printer, kind]);

const platform = Object.getOwnPropertyDescriptor(process, "platform");

beforeEach(() => {
  Object.defineProperty(process, "platform", {
    value: "win32",
    configurable: true,
  });
  spooler.jobs = [];
  tickets = [];
  journal = emptyJournal();
  return () => {
    if (platform) {
      Object.defineProperty(process, "platform", platform);
    }
  };
});

describe("which printer each slip reaches", () => {
  it("counter order: the KOT when it is placed, the bill at the counter", async () => {
    tickets = [ticket(1)];
    await queue().run();
    await printBill("BILL TC/1");
    expect(where()).toEqual([
      ["Kitchen printer", "kot"],
      ["Bill printer", "bill"],
    ]);
  });

  it("held order, settled later: the kitchen gets it once, before payment", async () => {
    tickets = [ticket(1)];
    const q = queue();
    await q.run();
    tickets[0].status = "settled";
    await q.run();
    await printBill("BILL TC/1");
    expect(where()).toEqual([
      ["Kitchen printer", "kot"],
      ["Bill printer", "bill"],
    ]);
  });

  it("QR order: the arrival KOT goes to the kitchen", async () => {
    tickets = [ticket(2, { serviceArea: "ac" })];
    await queue().run();
    expect(where()).toEqual([["Kitchen printer", "kot"]]);
  });

  it("KOT reprint: the kitchen, headed REPRINT", async () => {
    tickets = [ticket(3)];
    const q = queue();
    await q.run();
    await q.run({ reprint: "kot-3" });
    expect(where()).toEqual([
      ["Kitchen printer", "kot"],
      ["Kitchen printer", "kot"],
    ]);
    expect(spooler.jobs[1]?.text).toContain("REPRINT");
  });

  it("bill reprint and Print again: the bill printer", async () => {
    await printBill("BILL TC/4");
    await printBill("BILL TC/4 REPRINT");
    expect(where()).toEqual([
      ["Bill printer", "bill"],
      ["Bill printer", "bill"],
    ]);
  });

  it("cancelled order: the CANCELLED slip goes to the kitchen", async () => {
    tickets = [ticket(5)];
    const q = queue();
    await q.run();
    tickets[0].status = "void";
    await q.run();
    expect(where()).toEqual([
      ["Kitchen printer", "kot"],
      ["Kitchen printer", "kot"],
    ]);
    expect(spooler.jobs[1]?.text).toContain("CANCELLED");
  });
});
