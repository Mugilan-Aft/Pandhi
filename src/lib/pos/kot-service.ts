import "server-only";

import { readFile } from "node:fs/promises";
import path from "node:path";

import { replaceFile } from "@/lib/files/replace-file";
import { listKitchenTickets, markKotPrinted } from "@/lib/kitchen/actions";
import {
  createKotQueue,
  emptyJournal,
  type KotJournal,
} from "@/lib/pos/kot-queue";
import {
  listPrinters,
  printerConfigDir,
  readPrinterSettings,
  updatePrinterSettings,
} from "@/lib/pos/printer-config";
import { answers, printerAddress } from "@/lib/pos/printer-reach";
import { printSlip } from "@/lib/pos/silent-print";

/** The KOT queue with this PC's real printers, files and database. */

const JOURNAL_FILE = "kot-journal.json";

async function readJournal(): Promise<KotJournal> {
  const dir = printerConfigDir();
  if (!dir) {
    return emptyJournal();
  }
  try {
    const data = JSON.parse(
      await readFile(path.join(dir, JOURNAL_FILE), "utf8"),
    ) as Partial<KotJournal>;
    return { sending: data.sending ?? {}, printed: data.printed ?? {} };
  } catch {
    return emptyJournal();
  }
}

async function writeJournal(journal: KotJournal): Promise<void> {
  const dir = printerConfigDir();
  if (!dir) {
    throw new Error("No settings folder for the KOT journal.");
  }
  await replaceFile(path.join(dir, JOURNAL_FILE), JSON.stringify(journal));
}

let portOf: { printer: string; port: string; at: number } | null = null;

async function reachable(printer: string | null): Promise<boolean> {
  if (!printer) {
    return true;
  }
  if (portOf?.printer !== printer || Date.now() - portOf.at > 60_000) {
    const found = (await listPrinters()).find((item) => item.name === printer);
    if (!found) {
      // Let the print itself report that the printer is not installed.
      return true;
    }
    portOf = { printer, port: found.port, at: Date.now() };
  }
  const address = await printerAddress(portOf.port);
  return address ? answers(address) : true;
}

function build() {
  return createKotQueue({
    now: Date.now,
    async settings() {
      let settings = await readPrinterSettings();
      if (!settings.kotSince || !settings.kotNonAcSince) {
        // First use: tickets from before this moment are not printed.
        const now = new Date().toISOString();
        settings = await updatePrinterSettings({
          kotSince: settings.kotSince ?? now,
          kotNonAcSince: settings.kotNonAcSince ?? now,
        });
      }
      return {
        printer: settings.kotPrinter ?? settings.billPrinter,
        isChosen: settings.kotPrinter !== null || settings.kotOnBillPrinter,
        cols: settings.kotCols,
        since: Date.parse(settings.kotSince ?? "") || Date.now(),
        nonAcSince: Date.parse(settings.kotNonAcSince ?? "") || Date.now(),
      };
    },
    async load(since) {
      const loaded = await listKitchenTickets(since.toISOString());
      if (loaded.error !== null) {
        throw new Error(loaded.error);
      }
      return loaded;
    },
    reachable,
    async print(text, target) {
      await printSlip(text, target === "kitchen" ? "kot" : "bill");
    },
    async mark(kotId) {
      const { error } = await markKotPrinted(kotId);
      if (error) {
        throw new Error(error);
      }
    },
    readJournal,
    writeJournal,
  });
}

// One queue per server, whichever bundle asks for it.
const KEY = Symbol.for("annamithra.kotQueue");

export function kotQueue(): ReturnType<typeof build> {
  const holder = globalThis as unknown as Record<
    symbol,
    ReturnType<typeof build> | undefined
  >;
  holder[KEY] ??= build();
  return holder[KEY];
}
