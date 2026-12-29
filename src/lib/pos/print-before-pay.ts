import { z } from "zod";

import type { Receipt } from "@/lib/pos/schema";

/**
 * The bill is printed before it is paid: place the order, print with
 * "Amount due", take the payment, settle. What is on paper is recorded by
 * the server (app.record_bill_print), which also decides whether a changed
 * bill needs a new print or a reason. No money is worked out here.
 */

const money = z.number().int();

const printStateSchema = z.object({
  total_paise: money,
  bills: z
    .array(
      z.object({
        id: z.uuid(),
        bill_no: z.string(),
        status: z.string(),
        total_paise: money,
        print_failed: z.boolean(),
        needs_print: z.boolean(),
        needs_approval: z.boolean(),
      }),
    )
    .min(1),
});

export type PrintState = {
  /** All bills of this order together, added up by the server. */
  totalPaise: number;
  /** One, or one for each counter. */
  bills: {
    id: string;
    billNo: string;
    status: string;
    totalPaise: number;
    /** Rev n: the payment is taken against this revision. */
    revisionNo?: number;
  }[];
  needsPrint: boolean;
  /** It changed after a print: the cashier says why. */
  needsReason: boolean;
  printFailed: boolean;
};

/** The server's answer for one order, or null when it cannot be read. */
export function readPrintState(value: unknown): PrintState | null {
  const parsed = printStateSchema.safeParse(value);
  if (!parsed.success) {
    return null;
  }
  const { bills, total_paise } = parsed.data;
  return {
    totalPaise: total_paise,
    bills: bills.map((bill) => ({
      id: bill.id,
      billNo: bill.bill_no,
      status: bill.status,
      totalPaise: bill.total_paise,
    })),
    needsPrint: bills.some((bill) => bill.needs_print),
    needsReason: bills.some((bill) => bill.needs_approval),
    printFailed: bills.some((bill) => bill.print_failed),
  };
}

export type PrintDeps = {
  load: (
    billId: string,
  ) => Promise<{ receipt: Receipt | null; error: string | null | undefined }>;
  print: (receipt: Receipt) => Promise<{ error: string | null }>;
  record: (input: {
    billId: string;
    totalPaise: number;
    printed: boolean;
  }) => Promise<{ error: string | null }>;
  readState: (
    billIds: string[],
  ) => Promise<{ state: PrintState | null; error: string | null }>;
};

/** Logs one print. Tried twice, so a short drop does not print paper twice. */
async function recordPrint(
  record: PrintDeps["record"],
  input: Parameters<PrintDeps["record"]>[0],
): Promise<string | null> {
  try {
    return (await record(input)).error;
  } catch {
    return (await record(input)).error;
  }
}

/**
 * Prints each bill of an order and records it. A printer problem never
 * stops the sale: it is logged as "printed: no" and returned as
 * `printError` to show. `error` means the bill could not be read or logged.
 */
export async function printOpenBills(
  billIds: string[],
  deps: PrintDeps,
): Promise<{
  receipts: Receipt[];
  state: PrintState | null;
  printError: string | null;
  error: string | null;
}> {
  const receipts: Receipt[] = [];
  let printError: string | null = null;
  const stop = (error: string) => ({
    receipts,
    state: null,
    printError,
    error,
  });
  for (const billId of billIds) {
    const loaded = await deps.load(billId);
    if (!loaded.receipt) {
      return stop(loaded.error ?? "The bill could not be loaded.");
    }
    receipts.push(loaded.receipt);
    const printed = await deps.print(loaded.receipt);
    printError ??= printed.error;
    const failed = await recordPrint(deps.record, {
      billId,
      totalPaise: loaded.receipt.totalPaise,
      printed: printed.error === null,
    });
    if (failed) {
      return stop(failed);
    }
  }
  const read = await deps.readState(billIds);
  if (!read.state) {
    return stop(read.error ?? "The bill could not be read.");
  }
  return { receipts, state: read.state, printError, error: null };
}
