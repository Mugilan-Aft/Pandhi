import type { KotSlip } from "@/lib/kitchen/actions";
import { PrintFailure, printErrorMessage } from "@/lib/pos/print-errors";
import { formatKotSlip } from "@/lib/pos/receipt-slip";

/**
 * The till's one KOT queue (docs/kitchen-printing.md). Everything it touches
 * is passed in, so the rules can be tested without a printer or a database.
 */

export type KitchenTicket = {
  slip: KotSlip;
  createdAt: string;
  orderType: string;
  serviceArea: string | null;
  status: string;
  replacesBillId: string | null;
  /** Voided by an edit before payment: the new bill's tickets say what changed. */
  isReplaced?: boolean;
};

/**
 * Takeaway, AC and Non-AC orders. A replacement bill is not cooked again:
 * only its added and cancel tickets, made by an edit before payment, print.
 */
export function printsInKitchen(
  ticket: Omit<
    KitchenTicket,
    "slip" | "createdAt" | "status" | "isReplaced"
  > & {
    slip?: { kind?: string };
  },
): boolean {
  if (ticket.replacesBillId) {
    const kind = ticket.slip?.kind;
    return (
      (kind === "added" || kind === "cancel") &&
      (ticket.orderType === "takeaway" || ticket.orderType === "dine_in")
    );
  }
  return ticket.orderType === "takeaway" || ticket.orderType === "dine_in";
}

export type KotJournal = {
  /** Being sent when last written: printed or not, nobody knows. */
  sending: Record<string, number>;
  /** `lines` are the bill lines that were on the paper. */
  printed: Record<
    string,
    { at: number; cancelled?: boolean; lines?: string[] }
  >;
};

export const emptyJournal = (): KotJournal => ({ sending: {}, printed: {} });

const DAY_MS = 24 * 60 * 60 * 1000;
export const KOT_MAX_AGE_MS = 12 * 60 * 60 * 1000;

export function pruneJournal(journal: KotJournal, now: number): KotJournal {
  const recent = (at: number) => now - at < DAY_MS;
  return {
    sending: Object.fromEntries(
      Object.entries(journal.sending).filter(([, at]) => recent(at)),
    ),
    printed: Object.fromEntries(
      Object.entries(journal.printed).filter(([, entry]) => recent(entry.at)),
    ),
  };
}

export type WaitingKot = {
  kotId: string;
  kotNo: number;
  billNo: string;
  ageSeconds: number;
};

export type KotQueueStatus = {
  /** "unset": no kitchen printer is chosen, and something waits for one. */
  state: "ok" | "unreachable" | "unset" | "error" | "off";
  message: string | null;
  printer: string | null;
  waiting: WaitingKot[];
};

export type KotQueueDeps = {
  now(): number;
  settings(): Promise<{
    printer: string | null;
    /** A kitchen printer, or the bill printer by the owner's own choice. */
    isChosen: boolean;
    cols: number;
    /** Tickets before this were handled before kitchen printing existed. */
    since: number;
    /** Non-AC tickets before this belong to a version that printed none. */
    nonAcSince: number;
  }>;
  load(since: Date): Promise<{ enabled: boolean; tickets: KitchenTicket[] }>;
  /** False when a network printer does not answer. */
  reachable(printer: string | null): Promise<boolean>;
  print(text: string, target: "kitchen" | "bill"): Promise<void>;
  /** Marks the ticket printed in the database. Throws when it cannot. */
  mark(kotId: string): Promise<void>;
  readJournal(): Promise<KotJournal>;
  writeJournal(journal: KotJournal): Promise<void>;
};

export type KotRequest = {
  /** Print this one ticket again, whatever its state, headed REPRINT. */
  reprint?: string;
  /** Send what is waiting to the bill printer this once. */
  onBillPrinter?: boolean;
};

export const NOT_REACHABLE =
  "The kitchen printer is not reachable. Check that it is switched on and on the same WiFi. KOTs print when it is back.";

export const NO_KITCHEN_PRINTER =
  "No kitchen printer is chosen on this PC. Choose it in Settings > Restaurant > Printer, or print these KOTs on the bill printer.";

export function createKotQueue(deps: KotQueueDeps) {
  let tail: Promise<unknown> = Promise.resolve();

  async function work(request: KotRequest): Promise<KotQueueStatus> {
    const now = deps.now();
    const settings = await deps.settings();
    const { enabled, tickets } = await deps.load(
      new Date(Math.max(settings.since, now - KOT_MAX_AGE_MS)),
    );
    const base = { printer: settings.printer, waiting: [] as WaitingKot[] };
    if (!enabled) {
      return { ...base, state: "off", message: null };
    }
    const journal = pruneJournal(await deps.readJournal(), now);
    const target = request.onBillPrinter ? "bill" : "kitchen";
    const byId = new Map(tickets.map((ticket) => [ticket.slip.kotId, ticket]));

    const isLive = (ticket: KitchenTicket) =>
      ticket.status === "open" || ticket.status === "settled";
    const due = tickets.filter(
      (ticket) =>
        printsInKitchen(ticket) &&
        isLive(ticket) &&
        (ticket.serviceArea !== "non_ac" ||
          Date.parse(ticket.createdAt) >= settings.nonAcSince) &&
        !ticket.slip.printedAt &&
        !journal.printed[ticket.slip.kotId],
    );
    const cancelled = tickets.filter((ticket) => {
      const entry = journal.printed[ticket.slip.kotId];
      return (
        ticket.status === "void" &&
        entry &&
        !entry.cancelled &&
        // Edited: the new bill's tickets say what changed. A cancellation
        // is never cancelled again.
        !ticket.isReplaced &&
        ticket.slip.kind !== "cancel"
      );
    });
    // An item added in the moment between printing a ticket and marking it
    // printed joins that ticket. The kitchen has no paper for it yet.
    const added = tickets.flatMap((ticket) => {
      const entry = journal.printed[ticket.slip.kotId];
      const known = entry?.lines;
      if (!known || entry.cancelled || !isLive(ticket)) {
        return [];
      }
      const lines = ticket.slip.lines.filter(
        (line) => line.id !== undefined && !known.includes(line.id),
      );
      return lines.length > 0
        ? [{ ...ticket, slip: { ...ticket.slip, lines } }]
        : [];
    });
    const again = request.reprint ? byId.get(request.reprint) : undefined;
    const waitingNow = (): WaitingKot[] =>
      [
        ...due.filter((ticket) => !journal.printed[ticket.slip.kotId]),
        ...added.filter((ticket) =>
          ticket.slip.lines.some(
            (line) =>
              !journal.printed[ticket.slip.kotId]?.lines?.includes(
                line.id ?? "",
              ),
          ),
        ),
      ].map((ticket) => ({
        kotId: ticket.slip.kotId,
        kotNo: ticket.slip.kotNo,
        billNo: ticket.slip.billNo,
        ageSeconds: Math.max(
          0,
          Math.round((now - Date.parse(ticket.createdAt)) / 1000),
        ),
      }));

    // Printed earlier, but the database could not be told at the time.
    for (const ticket of tickets) {
      if (!ticket.slip.printedAt && journal.printed[ticket.slip.kotId]) {
        await deps.mark(ticket.slip.kotId).catch(() => {});
      }
    }

    if (request.reprint && !again) {
      return {
        ...base,
        state: "error",
        message: "This KOT is too old to print again from here.",
        waiting: waitingNow(),
      };
    }
    if (
      due.length === 0 &&
      added.length === 0 &&
      cancelled.length === 0 &&
      !again
    ) {
      await deps.writeJournal(journal);
      return { ...base, state: "ok", message: null };
    }
    if (target === "kitchen" && !settings.isChosen) {
      return {
        ...base,
        state: "unset",
        message: NO_KITCHEN_PRINTER,
        waiting: waitingNow(),
      };
    }
    if (target === "kitchen" && !(await deps.reachable(settings.printer))) {
      return {
        ...base,
        state: "unreachable",
        message: NOT_REACHABLE,
        waiting: waitingNow(),
      };
    }

    const send = async (
      ticket: KitchenTicket,
      heading?: "REPRINT" | "CANCELLED",
    ) => {
      const id = ticket.slip.kotId;
      if (ticket.slip.lines.length > 0) {
        const unsure = journal.sending[id] !== undefined;
        journal.sending[id] = now;
        await deps.writeJournal(journal);
        try {
          await deps.print(
            formatKotSlip(
              ticket.slip,
              settings.cols,
              heading ?? (unsure ? "REPRINT" : undefined),
            ),
            target,
          );
        } catch (error) {
          // The spooler refused it, so it certainly did not print.
          delete journal.sending[id];
          await deps.writeJournal(journal);
          throw error;
        }
      }
      delete journal.sending[id];
      journal.printed[id] = {
        at: now,
        lines: [
          ...new Set([
            ...(journal.printed[id]?.lines ?? []),
            ...ticket.slip.lines.flatMap((line) => line.id ?? []),
          ]),
        ],
        ...(heading === "CANCELLED" ? { cancelled: true } : {}),
      };
      await deps.writeJournal(journal);
    };

    try {
      if (again) {
        await send(again, "REPRINT");
        await deps.mark(again.slip.kotId).catch(() => {});
      }
      for (const ticket of due) {
        if (journal.printed[ticket.slip.kotId]) {
          continue;
        }
        await send(ticket);
        await deps.mark(ticket.slip.kotId).catch(() => {});
      }
      for (const ticket of added) {
        await send(ticket);
      }
      for (const ticket of cancelled) {
        await send(ticket, "CANCELLED");
      }
    } catch (error) {
      return {
        ...base,
        state: "error",
        message:
          error instanceof PrintFailure
            ? printErrorMessage(error.code, error.printer, "kot")
            : "The KOT could not be printed.",
        waiting: waitingNow(),
      };
    }
    return { ...base, state: "ok", message: null };
  }

  return {
    /** Runs after whatever is already printing, never beside it. */
    run(request: KotRequest = {}): Promise<KotQueueStatus> {
      const next = tail.then(() => work(request));
      tail = next.catch(() => {});
      return next;
    },
  };
}
