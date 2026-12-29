"use client";

import { useCallback, useEffect, useRef } from "react";

import {
  listUnprintedQrKots,
  markKotPrinted,
  type KotSlip,
} from "@/lib/kitchen/actions";
import { slipsForArrivalPrint } from "@/lib/pos/arrival-kot";
import { PRINT_PAPER, requestPrint } from "@/lib/pos/print-bridge";
import { formatKotSlip } from "@/lib/pos/receipt-slip";
import { subscribeLiveTopic } from "@/lib/live/client";

const POLL_MS = 12_000;

/**
 * On the counter till: watch for new customer_qr KOTs and print each once
 * as soon as it exists (after staff accept when approval is on). Uses the
 * kitchen live tick plus a short poll so a missed websocket still prints.
 */
export function ArrivalKotPrinter({
  enabled,
  paused = false,
  receiptCols = 48,
  onMessage,
}: {
  /** Restaurant print_counter_kot master switch. */
  enabled: boolean;
  /**
   * When true (cashier mid-checkout or printing a bill), queue arrival
   * prints so QR orders never steal the till from another bill.
   */
  paused?: boolean;
  receiptCols?: number;
  onMessage?: (message: string) => void;
}) {
  const printing = useRef(false);
  const attempted = useRef<Set<string>>(new Set());
  const pausedRef = useRef(paused);

  useEffect(() => {
    pausedRef.current = paused;
  }, [paused]);

  const flush = useCallback(async () => {
    if (!enabled || printing.current || pausedRef.current) {
      return;
    }
    printing.current = true;
    try {
      const loaded = await listUnprintedQrKots();
      if (loaded.error) {
        // Never interrupt an active checkout with a banner.
        if (!pausedRef.current) {
          onMessage?.(loaded.error);
        }
        return;
      }
      const pending = slipsForArrivalPrint(loaded.slips).filter(
        (slip) => !attempted.current.has(slip.kotId),
      );
      for (const slip of pending) {
        if (pausedRef.current) {
          break;
        }
        const ok = await printArrivalSlip(slip, receiptCols);
        if (!ok) {
          if (!pausedRef.current) {
            onMessage?.(
              `KOT ${slip.kotNo} for ${slip.billNo || "order"} did not print — open Requests to re-print.`,
            );
          }
          // Leave printed_at null so settlement / Requests can retry.
          continue;
        }
        attempted.current.add(slip.kotId);
        const marked = await markKotPrinted(slip.kotId);
        if (marked.error && !pausedRef.current) {
          onMessage?.(marked.error);
        }
      }
    } finally {
      printing.current = false;
    }
  }, [enabled, onMessage, receiptCols]);

  useEffect(() => {
    if (!enabled) {
      return;
    }
    void flush();
    const unsubscribe = subscribeLiveTopic("kitchen", {
      onChange: () => {
        void flush();
      },
    });
    const timer = window.setInterval(() => {
      void flush();
    }, POLL_MS);
    return () => {
      unsubscribe();
      window.clearInterval(timer);
    };
  }, [enabled, flush]);

  // Resume any tickets that waited while checkout was open.
  useEffect(() => {
    if (!enabled || paused) {
      return;
    }
    void flush();
  }, [enabled, paused, flush]);

  return null;
}

async function printArrivalSlip(
  slip: KotSlip,
  cols: number,
): Promise<boolean> {
  if (slip.lines.length === 0) {
    return true;
  }
  const text = formatKotSlip(slip, cols);
  const result = await requestPrint({
    kind: "kot",
    paper: PRINT_PAPER,
    billId: undefined,
    text,
  });
  return !result.error;
}
