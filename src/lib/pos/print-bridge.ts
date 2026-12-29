import { whileBlocking } from "@/lib/desktop/update-blockers";

export const PRINT_EVENT = "pos-print";

/** Every bill and KOT prints on one 80 mm roll. */
export const PRINT_PAPER = "80mm";

export type PrintPaper = typeof PRINT_PAPER;

export type PrintRequest = {
  kind: "bill" | "kot" | "test" | "test-kot";
  paper: PrintPaper;
  billId?: string;
  /**
   * Pre-formatted monospace slip from formatReceiptSlip / formatKotSlip /
   * formatPrinterTestSlip. Required — scraping HTML is not allowed (it
   * produced the old Item/Qty/Rate layout and mid-word wraps).
   */
  text: string;
};

type PrintBridge = (request: PrintRequest) => boolean | void;

/**
 * Prints on the Windows default printer (the 80 mm bill printer). The
 * browser print window is not opened. A bridge installed on
 * `window.__posPrintBridge` may still take the job first.
 */
export async function requestPrint(
  request: PrintRequest,
): Promise<{ error: string | null }> {
  if (typeof window === "undefined") {
    return { error: null };
  }
  const bridge = (window as Window & { __posPrintBridge?: PrintBridge })
    .__posPrintBridge;
  window.dispatchEvent(new CustomEvent(PRINT_EVENT, { detail: request }));
  if (bridge?.(request) === true) {
    return { error: null };
  }
  const text = request.text.trim();
  if (!text) {
    return { error: "The bill was not ready to print." };
  }
  try {
    // An update waits while this prints (docs/desktop-updates.md).
    const response = await whileBlocking("printing", () =>
      fetch("/api/print/receipt", {
        method: "POST",
        headers: { "content-type": "application/json" },
        // The server chooses the printer for this kind of slip.
        body: JSON.stringify({ text, kind: request.kind }),
      }),
    );
    if (!response.ok) {
      const body = (await response.json().catch(() => null)) as {
        error?: string;
      } | null;
      return { error: body?.error ?? "The bill could not be printed." };
    }
    return { error: null };
  } catch {
    return { error: "The bill could not be printed." };
  }
}
