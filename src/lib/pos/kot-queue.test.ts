import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  createKotQueue,
  emptyJournal,
  KOT_MAX_AGE_MS,
  NO_KITCHEN_PRINTER,
  printsInKitchen,
  type KitchenTicket,
  type KotJournal,
} from "@/lib/pos/kot-queue";
import { PrintFailure } from "@/lib/pos/print-errors";

const NOW = Date.parse("2026-12-08T12:00:00Z");

function ticket(no: number, extra: Partial<KitchenTicket> = {}): KitchenTicket {
  return {
    createdAt: new Date(NOW - 5000).toISOString(),
    orderType: "takeaway",
    serviceArea: null,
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
      roomName: "Takeaway",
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

describe("printsInKitchen", () => {
  it("follows the agreed table", () => {
    const rule = (
      orderType: string,
      serviceArea: string | null = null,
      replacesBillId: string | null = null,
      kind: "order" | "added" | "cancel" = "order",
    ) =>
      printsInKitchen({
        orderType,
        serviceArea,
        replacesBillId,
        slip: { kind },
      });
    expect(rule("takeaway")).toBe(true);
    expect(rule("dine_in", "ac")).toBe(true);
    expect(rule("dine_in", "non_ac")).toBe(true);
    expect(rule("dine_in", null)).toBe(true);
    expect(rule("delivery")).toBe(false);
    expect(rule("aggregator")).toBe(false);
    expect(rule("takeaway", null, "edited-bill")).toBe(false);
    // Edited before payment: only what changed goes to the kitchen.
    expect(rule("takeaway", null, "edited-bill", "added")).toBe(true);
    expect(rule("dine_in", "non_ac", "edited-bill", "cancel")).toBe(true);
  });
});

describe("KOT queue", () => {
  let tickets: KitchenTicket[];
  let journal: KotJournal;
  let printed: { text: string; target: string }[];
  let marked: string[];
  let isReachable: boolean;
  let isChosen: boolean;
  let nonAcSince: number;
  let enabled: boolean;
  let printError: Error | null;
  let markFails: boolean;
  let now: number;
  let loadedSince: Date | null;

  const queue = () =>
    createKotQueue({
      now: () => now,
      settings: async () => ({
        printer: isChosen ? "Kitchen" : null,
        isChosen,
        cols: 48,
        since: NOW - 3_600_000,
        nonAcSince,
      }),
      load: async (since) => {
        loadedSince = since;
        return { enabled, tickets: structuredClone(tickets) };
      },
      reachable: async () => isReachable,
      print: async (text, target) => {
        if (printError) {
          throw printError;
        }
        printed.push({ text, target });
      },
      mark: async (id) => {
        if (markFails) {
          throw new Error("offline");
        }
        marked.push(id);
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

  beforeEach(() => {
    tickets = [];
    journal = emptyJournal();
    printed = [];
    marked = [];
    isReachable = true;
    isChosen = true;
    nonAcSince = NOW - 3_600_000;
    enabled = true;
    printError = null;
    markFails = false;
    now = NOW;
    loadedSince = null;
  });

  it("prints each new ticket once, however many windows ask", async () => {
    tickets = [ticket(1), ticket(2)];
    const q = queue();
    await Promise.all([q.run(), q.run(), q.run()]);
    expect(printed.map((job) => job.target)).toEqual(["kitchen", "kitchen"]);
    expect(printed[0]?.text).toContain("Dosa 1");
    expect(marked).toEqual(["kot-1", "kot-2"]);
  });

  it("prints Non-AC orders, from a QR and from the counter", async () => {
    const qr = ticket(1, { orderType: "dine_in", serviceArea: "non_ac" });
    qr.slip.source = "customer_qr";
    const typed = ticket(2, { orderType: "dine_in", serviceArea: "non_ac" });
    typed.slip.source = "counter";
    tickets = [qr, typed];
    await queue().run();
    expect(printed).toHaveLength(2);
  });

  it("does not print the Non-AC tickets from before the update", async () => {
    // They were never marked printed, because Non-AC printed none then.
    nonAcSince = NOW - 1000;
    tickets = [
      ticket(1, { orderType: "dine_in", serviceArea: "non_ac" }),
      ticket(2, { orderType: "dine_in", serviceArea: "ac" }),
      ticket(3, {
        orderType: "dine_in",
        serviceArea: "non_ac",
        createdAt: new Date(NOW).toISOString(),
      }),
    ];
    const status = await queue().run();
    expect(printed.map((job) => /Dosa [0-9]/.exec(job.text)?.[0])).toEqual([
      "Dosa 2",
      "Dosa 3",
    ]);
    expect(status.waiting).toEqual([]);
  });

  it("an edit before payment sends only what changed", async () => {
    tickets = [ticket(1)];
    const q = queue();
    await q.run();
    // The printed bill is voided and replaced by an edit.
    tickets[0].status = "void";
    tickets[0].isReplaced = true;
    const added = ticket(2, { replacesBillId: "bill-1" });
    added.slip.kind = "added";
    const gone = ticket(3, { replacesBillId: "bill-1" });
    gone.slip.kind = "cancel";
    tickets.push(added, gone);
    await q.run();
    await q.run();
    expect(printed).toHaveLength(3);
    expect(printed[1]?.text).toContain("*** ADDED ***");
    expect(printed[1]?.text).toContain("Dosa 2");
    expect(printed[2]?.text).toContain("*** CANCELLED ***");
    expect(printed[2]?.text).toContain("Dosa 3");
    expect(printed.map((job) => job.text).join()).not.toMatch(
      /CANCELLED[\s\S]*Dosa 1/,
    );
  });

  it("never cancels a cancellation when its bill is deleted", async () => {
    const gone = ticket(3, { replacesBillId: "bill-1" });
    gone.slip.kind = "cancel";
    tickets = [gone];
    const q = queue();
    await q.run();
    tickets[0].status = "void";
    await q.run();
    expect(printed).toHaveLength(1);
  });

  it("leaves out edited, delivery and already printed tickets", async () => {
    tickets = [
      ticket(2, { replacesBillId: "old" }),
      ticket(3, { orderType: "delivery" }),
      ticket(4, { status: "returned" }),
    ];
    const done = ticket(5);
    done.slip.printedAt = "2026-12-08T11:00:00Z";
    tickets.push(done);
    const status = await queue().run();
    expect(printed).toEqual([]);
    expect(status).toMatchObject({ state: "ok", waiting: [] });
  });

  it("never reaches back before kitchen printing was set up, or 12 hours", async () => {
    const q = queue();
    await q.run();
    expect(loadedSince?.getTime()).toBe(NOW - 3_600_000);
    now = NOW + 30 * 3_600_000;
    await q.run();
    expect(loadedSince?.getTime()).toBe(now - KOT_MAX_AGE_MS);
  });

  it("holds tickets while the printer is off and prints once when it is back", async () => {
    tickets = [ticket(1)];
    isReachable = false;
    const q = queue();
    const off = await q.run();
    expect(off.state).toBe("unreachable");
    expect(off.waiting).toMatchObject([{ kotNo: 1, ageSeconds: 5 }]);
    expect(printed).toEqual([]);
    expect(marked).toEqual([]);
    isReachable = true;
    await q.run();
    await q.run();
    expect(printed).toHaveLength(1);
    expect(printed[0]?.text).not.toContain("REPRINT");
  });

  it("reports a refused job and tries it again as an ordinary KOT", async () => {
    tickets = [ticket(1)];
    printError = new PrintFailure("SPOOL_FAILED", "Kitchen");
    const q = queue();
    expect(await q.run()).toMatchObject({
      state: "error",
      message: expect.stringMatching(/^The KOT could not be sent to "Kitchen"/),
      waiting: [{ kotNo: 1 }],
    });
    printError = null;
    expect((await q.run()).state).toBe("ok");
    expect(printed[0]?.text).not.toContain("REPRINT");
  });

  it("prints again as REPRINT when the app stopped part-way", async () => {
    tickets = [ticket(1)];
    journal.sending["kot-1"] = NOW - 60_000;
    await queue().run();
    expect(printed).toHaveLength(1);
    expect(printed[0]?.text).toContain("REPRINT");
  });

  it("does not print twice when only the marking failed", async () => {
    tickets = [ticket(1)];
    markFails = true;
    const q = queue();
    await q.run();
    await q.run();
    expect(printed).toHaveLength(1);
    markFails = false;
    await q.run();
    expect(printed).toHaveLength(1);
    expect(marked).toEqual(["kot-1"]);
  });

  it("tells the kitchen once when a printed order is voided", async () => {
    tickets = [ticket(1), ticket(2, { status: "void" })];
    const q = queue();
    await q.run();
    tickets[0].status = "void";
    await q.run();
    await q.run();
    expect(printed).toHaveLength(2);
    expect(printed[1]?.text).toContain("CANCELLED");
    expect(printed[1]?.text).toContain("Dosa 1");
  });

  it("prints an item that joined a ticket just after it printed", async () => {
    tickets = [ticket(1)];
    const q = queue();
    await q.run();
    tickets[0].slip.lines.push({
      id: "line-late",
      qty: 2,
      itemName: "Late Vada",
      variantName: "",
      note: null,
    });
    expect((await q.run()).state).toBe("ok");
    expect(printed).toHaveLength(2);
    expect(printed[1]?.text).toContain("2x Late Vada");
    expect(printed[1]?.text).not.toContain("Dosa 1");
    await q.run();
    expect(printed).toHaveLength(2);
  });

  it("can reprint one ticket, and use the bill printer when asked", async () => {
    tickets = [ticket(1)];
    const q = queue();
    await q.run();
    await q.run({ reprint: "kot-1" });
    expect(printed[1]?.text).toContain("REPRINT");
    isReachable = false;
    tickets.push(ticket(2));
    await q.run({ onBillPrinter: true });
    expect(printed[2]).toMatchObject({ target: "bill" });
    expect((await q.run({ reprint: "gone" })).state).toBe("error");
  });

  it("asks before it prints at the counter when no kitchen printer is chosen", async () => {
    tickets = [ticket(1)];
    isChosen = false;
    const q = queue();
    expect(await q.run()).toMatchObject({
      state: "unset",
      message: NO_KITCHEN_PRINTER,
      waiting: [{ kotNo: 1 }],
    });
    expect((await q.run({ reprint: "kot-1" })).state).toBe("unset");
    expect(printed).toEqual([]);
    expect(marked).toEqual([]);

    // The cashier said yes, for what is waiting now only.
    expect((await q.run({ onBillPrinter: true })).state).toBe("ok");
    expect(printed).toMatchObject([{ target: "bill" }]);
    tickets.push(ticket(2));
    expect((await q.run()).state).toBe("unset");
    expect(printed).toHaveLength(1);

    // A kitchen printer is chosen: the waiting ticket goes there.
    isChosen = true;
    await q.run();
    expect(printed[1]).toMatchObject({ target: "kitchen" });
  });

  it("says nothing about a missing kitchen printer while nothing waits", async () => {
    isChosen = false;
    expect((await queue().run()).state).toBe("ok");
  });

  it("does nothing when KOT printing is switched off", async () => {
    tickets = [ticket(1)];
    enabled = false;
    expect((await queue().run()).state).toBe("off");
    expect(printed).toEqual([]);
  });

  it("keeps working after an unexpected failure", async () => {
    tickets = [ticket(1)];
    const q = queue();
    const load = vi.spyOn(Date, "parse").mockImplementationOnce(() => {
      throw new Error("boom");
    });
    isReachable = false;
    await expect(q.run()).rejects.toThrow("boom");
    load.mockRestore();
    isReachable = true;
    expect((await q.run()).state).toBe("ok");
  });
});
