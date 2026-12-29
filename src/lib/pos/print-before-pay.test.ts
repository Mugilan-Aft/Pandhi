import { describe, expect, it, vi } from "vitest";

import {
  printOpenBills,
  readPrintState,
  type PrintDeps,
} from "@/lib/pos/print-before-pay";
import type { Receipt } from "@/lib/pos/schema";

const A = "11111111-1111-4111-8111-1111111111a1";
const B = "11111111-1111-4111-8111-1111111111b1";

function receipt(billId: string, totalPaise: number): Receipt {
  return {
    restaurantName: "Annamithra",
    legalName: null,
    address: null,
    gstin: null,
    fssai: null,
    billId,
    billNo: `HC/${totalPaise}`,
    note: null,
    tableName: null,
    orderType: "takeaway",
    subtotalPaise: totalPaise,
    discountPaise: 0,
    roundOffPaise: 0,
    totalPaise,
    taxablePaise: totalPaise,
    cgstPaise: 0,
    sgstPaise: 0,
    igstPaise: 0,
    lines: [],
    payments: [],
    items: [],
  };
}

function state(id: string, total: number, extra: Record<string, unknown> = {}) {
  return {
    id,
    bill_no: `HC/${total}`,
    status: "open",
    total_paise: total,
    printed_total_paise: total,
    printed_at: "2026-12-08T10:00:00Z",
    print_failed: false,
    needs_print: false,
    needs_approval: false,
    ...extra,
  };
}

function deps(over: Partial<PrintDeps> = {}) {
  const log: string[] = [];
  const full: PrintDeps = {
    load: vi.fn(async (id: string) => ({
      receipt: receipt(id, id === A ? 10000 : 5000),
      error: null,
    })),
    print: vi.fn(async (bill: Receipt) => {
      log.push(`print ${bill.billNo}`);
      return { error: null };
    }),
    record: vi.fn(
      async (input: {
        billId: string;
        totalPaise: number;
        printed: boolean;
      }) => {
        log.push(`record ${input.totalPaise} ${input.printed}`);
        return { error: null };
      },
    ),
    readState: vi.fn(async (ids: string[]) => ({
      state: readPrintState({
        total_paise: 15000,
        bills: ids.map((id) => state(id, id === A ? 10000 : 5000)),
      }),
      error: null,
    })),
    ...over,
  };
  return { full, log };
}

describe("printOpenBills", () => {
  it("prints every counter bill and records the total on each paper", async () => {
    const { full, log } = deps();
    const result = await printOpenBills([A, B], full);
    expect(log).toEqual([
      "print HC/10000",
      "record 10000 true",
      "print HC/5000",
      "record 5000 true",
    ]);
    expect(result.error).toBeNull();
    expect(result.printError).toBeNull();
    // The sum is the server's, never added up here.
    expect(result.state?.totalPaise).toBe(15000);
    expect(result.state?.needsPrint).toBe(false);
  });

  it("goes on with payment when the printer fails, logged as not printed", async () => {
    const { full, log } = deps({
      print: vi.fn(async (bill: Receipt) => ({
        error: bill.billId === A ? "The printer is out of paper." : null,
      })),
    });
    const result = await printOpenBills([A, B], full);
    expect(log).toEqual(["record 10000 false", "record 5000 true"]);
    expect(result.error).toBeNull();
    expect(result.printError).toBe("The printer is out of paper.");
    expect(result.state).not.toBeNull();
  });

  it("stops when the bill cannot be read: nothing was printed", async () => {
    const { full } = deps({
      load: vi.fn(async () => ({ receipt: null, error: "No internet." })),
    });
    const result = await printOpenBills([A], full);
    expect(result.error).toBe("No internet.");
    expect(full.print).not.toHaveBeenCalled();
    expect(full.record).not.toHaveBeenCalled();
  });

  it("tries once more to log a print, so paper is not printed twice", async () => {
    const record = vi
      .fn()
      .mockRejectedValueOnce(new Error("offline"))
      .mockResolvedValueOnce({ error: null });
    const { full } = deps({ record });
    const result = await printOpenBills([A], full);
    expect(record).toHaveBeenCalledTimes(2);
    expect(full.print).toHaveBeenCalledTimes(1);
    expect(result.error).toBeNull();
  });

  it("says so when the print could not be logged", async () => {
    const { full } = deps({
      record: vi.fn(async () => ({ error: "Bill was not found" })),
    });
    const result = await printOpenBills([A], full);
    expect(result.error).toBe("Bill was not found");
  });
});

describe("readPrintState", () => {
  it("needs a print or a manager when any bill does", () => {
    const read = readPrintState({
      total_paise: 15000,
      bills: [
        state(A, 10000),
        state(B, 5000, {
          needs_print: true,
          needs_approval: true,
          print_failed: true,
        }),
      ],
    });
    expect(read).toMatchObject({
      needsPrint: true,
      needsReason: true,
      printFailed: true,
      totalPaise: 15000,
    });
    expect(read?.bills.map((bill) => bill.id)).toEqual([A, B]);
  });

  it("returns null for anything else", () => {
    expect(readPrintState(null)).toBeNull();
    expect(readPrintState({ total_paise: 1, bills: [] })).toBeNull();
  });
});
