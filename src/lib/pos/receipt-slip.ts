import { PRODUCT_CREDIT } from "@/lib/brand";
import { formatRupees } from "@/lib/money/format";
import { variantLabel } from "@/lib/menu/variant-label";
import type { Receipt } from "@/lib/pos/schema";
import {
  billTokenNo,
  formatBillDateShort,
  formatBillTime,
  formatColumnAmount,
  gstRateLabels,
  paymentMethodName,
} from "@/lib/pos/receipt-format";
import {
  asciiShopName,
  containsTamil,
  footerTextForSlip,
  logoMarker,
  tamilMarker,
} from "@/lib/pos/tamil-text";

/** Cash handed over at the till, for the printed bill only. */
export type CashTender = { receivedPaise: number; changePaise: number };

/** Standard 80 mm Font A width. */
export const RECEIPT_COLS_80 = 48;

/** Below this, long item names wrap onto a second line. */
export const RECEIPT_COLS_NARROW = 32;

const orderLabel: Record<string, string> = {
  dine_in: "Dine-in",
  takeaway: "Takeaway",
  delivery: "Delivery",
  aggregator: "Aggregator",
};

function present(value: string | null | undefined): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

/** Digits for the roll (no ₹ — many thermal fonts lack it). */
function rsAmount(paise: number): string {
  return `Rs. ${formatColumnAmount(paise)}`;
}

function dash(cols: number): string {
  return "-".repeat(cols);
}

/** Centre text in a fixed width. */
export function centerLine(text: string, cols: number): string {
  const trimmed = text.replace(/\s+/g, " ").trim();
  if (trimmed.length >= cols) {
    return trimmed.slice(0, cols);
  }
  const pad = cols - trimmed.length;
  const left = Math.floor(pad / 2);
  return `${" ".repeat(left)}${trimmed}${" ".repeat(pad - left)}`;
}

/** Wrap on spaces only (never mid-word), except when a single token is longer than the width. */
export function wrapWords(text: string, cols: number): string[] {
  const words = text.replace(/\s+/g, " ").trim().split(" ").filter(Boolean);
  if (words.length === 0) {
    return [];
  }
  const lines: string[] = [];
  let current = "";
  for (const word of words) {
    if (word.length > cols) {
      if (current) {
        lines.push(current);
        current = "";
      }
      for (let i = 0; i < word.length; i += cols) {
        lines.push(word.slice(i, i + cols));
      }
      continue;
    }
    const next = current ? `${current} ${word}` : word;
    if (next.length <= cols) {
      current = next;
    } else {
      lines.push(current);
      current = word;
    }
  }
  if (current) {
    lines.push(current);
  }
  return lines;
}

/**
 * Label left, value right. Long values wrap under the value column.
 * Labels never wrap.
 */
export function labelValueLines(
  label: string,
  value: string,
  cols: number,
): string[] {
  const gap = 1;
  const labelWidth = Math.min(label.length, Math.floor(cols / 2));
  const valueWidth = cols - labelWidth - gap;
  const left = label.slice(0, labelWidth).padEnd(labelWidth, " ");
  const chunks = wrapWords(value, Math.max(4, valueWidth));
  if (chunks.length === 0) {
    return [
      `${left}${" ".repeat(gap)}${"".padStart(valueWidth, " ")}`.trimEnd(),
    ];
  }
  return chunks.map((chunk, index) => {
    const padded = chunk.padStart(valueWidth, " ");
    if (index === 0) {
      return `${left}${" ".repeat(gap)}${padded}`;
    }
    return `${" ".repeat(labelWidth + gap)}${padded}`;
  });
}

/** Left text + right-aligned value on one line. */
export function pairLine(left: string, right: string, cols: number): string {
  const gap = 1;
  const maxLeft = Math.max(4, cols - right.length - gap);
  const clipped =
    left.length > maxLeft
      ? `${left.slice(0, Math.max(1, maxLeft - 1))}…`
      : left;
  const pad = Math.max(gap, cols - clipped.length - right.length);
  return `${clipped}${" ".repeat(pad)}${right}`.slice(0, cols);
}

/**
 * Two columns for the Date/Time / order-type block.
 * Wraps each side on spaces — never clips mid-word (fixes Cashier truncation).
 */
export function twoColLines(
  left: string,
  right: string,
  cols: number,
): string[] {
  const leftWidth = Math.floor(cols / 2);
  const rightWidth = cols - leftWidth;
  const leftParts = left.trim() ? wrapWords(left.trim(), leftWidth) : [""];
  const rightParts = right.trim() ? wrapWords(right.trim(), rightWidth) : [""];
  const rows = Math.max(leftParts.length, rightParts.length, 1);
  const out: string[] = [];
  for (let i = 0; i < rows; i++) {
    const L = (leftParts[i] ?? "").padEnd(leftWidth, " ");
    const R = (rightParts[i] ?? "").padEnd(rightWidth, " ");
    out.push(`${L}${R}`.slice(0, cols));
  }
  return out;
}

/** Single-row helper for tests / short values. */
export function twoCol(left: string, right: string, cols: number): string {
  return twoColLines(left, right, cols)[0] ?? "".padEnd(cols, " ");
}

/**
 * Wrap an address for the Tamil raster block: prefer ≤3 lines, never mid-word,
 * never mid-number, never silently drop words.
 */
export function packAddressLines(address: string, cols: number): string[] {
  const trimmed = address.replace(/\s+/g, " ").trim();
  if (!trimmed) {
    return [];
  }
  let width = Math.min(Math.max(24, Math.floor(cols * 0.75)), cols);
  let lines = wrapWords(trimmed, width);
  while (lines.length > 3 && width < cols) {
    width = Math.min(cols, width + 4);
    lines = wrapWords(trimmed, width);
  }
  return lines;
}

function orderTypeLabel(receipt: Receipt): string {
  if (receipt.orderType === "takeaway") {
    return "Takeaway";
  }
  if (receipt.roomName === "Non-AC" || receipt.serviceArea === "non_ac") {
    return present(receipt.tableName)
      ? `Non-AC: ${receipt.tableName}`
      : "Non-AC";
  }
  if (present(receipt.tableName)) {
    return `Dine In: ${receipt.tableName}`;
  }
  return orderLabel[receipt.orderType] ?? receipt.orderType;
}

/** Item | Qty | Price | Amount columns (Brahmins-style). */
function itemTableWidths(cols: number): {
  name: number;
  qty: number;
  rate: number;
  amount: number;
} {
  // Prefer readable amounts; squeeze the name on narrow rolls.
  const qty = 4;
  const rate = cols >= 40 ? 9 : 7;
  const amount = cols >= 40 ? 10 : 8;
  const gaps = 3;
  const name = Math.max(8, cols - qty - rate - amount - gaps);
  return { name, qty, rate, amount };
}

function itemHeader(cols: number): string {
  const w = itemTableWidths(cols);
  return (
    `${"Item".padEnd(w.name, " ")} ` +
    `${"Qty.".padStart(w.qty, " ")} ` +
    `${"Price".padStart(w.rate, " ")} ` +
    `${"Amount".padStart(w.amount, " ")}`
  ).slice(0, cols);
}

function itemRows(
  name: string,
  qty: number,
  ratePaise: number,
  amountPaise: number,
  cols: number,
): string[] {
  const w = itemTableWidths(cols);
  const qtyText = String(qty).padStart(w.qty, " ");
  const rateText = formatColumnAmount(ratePaise).padStart(w.rate, " ");
  const amountText = formatColumnAmount(amountPaise).padStart(w.amount, " ");
  const wrapped = wrapWords(name, w.name);
  return wrapped.map((part, index) => {
    if (index === 0) {
      return `${part.padEnd(w.name, " ")} ${qtyText} ${rateText} ${amountText}`.slice(
        0,
        cols,
      );
    }
    return part.slice(0, cols);
  });
}

function gstCombinedLabel(rates: ReturnType<typeof gstRateLabels>): string {
  if (rates.igst) {
    return `SGST + CGST (${rates.igst})`;
  }
  return "SGST + CGST";
}

/**
 * Fixed-width monospace bill for the Windows 80 mm roll.
 * Layout matches the Brahmins Thatte Idli reference: Item/Qty/Price/Amount,
 * Token No., Grand Total.
 */
export function formatReceiptSlip(
  receipt: Receipt,
  options: {
    cashTender?: CashTender | null;
    cols?: number;
    /** Printed before payment: "Amount due", and no payment or points lines. */
    isProvisional?: boolean;
  } = {},
): string {
  const cols = options.cols ?? RECEIPT_COLS_80;
  const cashTender = options.cashTender ?? null;
  const isProvisional = options.isProvisional ?? false;
  const tz = receipt.timeZone ?? "Asia/Kolkata";
  const lines: string[] = [];
  const push = (line = "") => {
    // Markers carry URLs / Tamil for the spooler — never clip them to cols.
    if (line.startsWith("@@")) {
      lines.push(line);
      return;
    }
    lines.push(line.slice(0, cols));
  };

  // Logo + shop name come from the restaurant profile (never a template).
  if (present(receipt.logoUrl)) {
    push(logoMarker(receipt.logoUrl));
  }
  const profileName = receipt.restaurantName.replace(/\s+/g, " ").trim();
  if (containsTamil(profileName)) {
    push(tamilMarker(profileName, "shop"));
  } else {
    const shopName = (asciiShopName(profileName) ?? profileName).toUpperCase();
    for (const line of wrapWords(shopName, cols)) {
      push(centerLine(line, cols));
    }
  }
  if (
    present(receipt.legalName) &&
    receipt.legalName.trim() !== receipt.restaurantName.trim()
  ) {
    const legal = receipt.legalName.replace(/\s+/g, " ").trim();
    if (containsTamil(legal)) {
      // Same small raster path as the address (footer renderer, small role).
      push(tamilMarker(packAddressLines(legal, cols).join("\n"), "small"));
    } else {
      for (const line of wrapWords(legal, cols)) {
        push(centerLine(line, cols));
      }
    }
  }
  if (present(receipt.address)) {
    const address = receipt.address.replace(/\s+/g, " ").trim();
    if (containsTamil(address)) {
      // Proven footer renderer (GS v 0) — never plain UTF-8 for Tamil.
      push(tamilMarker(packAddressLines(address, cols).join("\n"), "small"));
    } else {
      for (const line of wrapWords(address, cols)) {
        push(centerLine(line, cols));
      }
    }
  }
  if (present(receipt.gstin)) {
    push(centerLine(`GST-${receipt.gstin}`, cols));
  }
  if (present(receipt.phone)) {
    push(centerLine(`Ph ${receipt.phone}`, cols));
  }
  push(dash(cols));

  // Same number, other items: the guest may hold an earlier print.
  const revision = receipt.revisionNo ?? 1;
  if (revision > 1) {
    push(centerLine(`REVISED BILL (Rev ${revision})`, cols));
    push(dash(cols));
  }

  const customerName = present(receipt.customerName)
    ? receipt.customerName.trim()
    : "";
  push(`Name: ${customerName}`.slice(0, cols));
  push(dash(cols));

  const dateShort = present(receipt.settledAt)
    ? formatBillDateShort(receipt.settledAt, tz)
    : "";
  const timeText = present(receipt.settledAt)
    ? formatBillTime(receipt.settledAt, tz)
    : "";
  const typeLabel = orderTypeLabel(receipt);
  for (const row of twoColLines(
    present(dateShort) ? `Date: ${dateShort}` : "",
    typeLabel,
    cols,
  )) {
    push(row);
  }
  if (present(timeText)) {
    push(`Time: ${timeText}`.slice(0, cols));
  }
  if (present(receipt.cashierName)) {
    for (const row of twoColLines(
      `Cashier: ${receipt.cashierName}`,
      "",
      cols,
    )) {
      push(row);
    }
  }
  const token = billTokenNo(receipt.billNo);
  push(`Token No.: ${token}`.slice(0, cols));
  // Full-width bold line — never squeezed into the right column.
  push(`Bill No.: ${receipt.billNo}`.slice(0, cols));
  if (present(receipt.customerPhone)) {
    push(`Phone: ${receipt.customerPhone}`.slice(0, cols));
  }
  if (present(receipt.note)) {
    for (const line of wrapWords(`Note: ${receipt.note}`, cols)) {
      push(line);
    }
  }

  push(dash(cols));
  push(itemHeader(cols));

  const items = receipt.items ?? [];
  const rates = gstRateLabels(items.map((item) => item.taxRateBp));
  let totalQty = 0;
  for (const item of items) {
    totalQty += item.qty;
    const name = [
      item.itemName,
      variantLabel(item.variantName),
      ...item.addons.map((addon) => `+ ${addon}`),
    ]
      .filter(present)
      .join(" ");
    for (const row of itemRows(
      name,
      item.qty,
      item.ratePaise,
      item.amountPaise,
      cols,
    )) {
      push(row);
    }
    if (present(item.note)) {
      for (const line of wrapWords(item.note, cols)) {
        push(`  ${line}`.slice(0, cols));
      }
    }
  }

  push(dash(cols));
  push(
    pairLine(
      `Total Qty: ${totalQty}`,
      `Sub Total ${formatColumnAmount(receipt.subtotalPaise)}`,
      cols,
    ),
  );
  if (receipt.discountPaise !== 0) {
    for (const row of labelValueLines(
      "Discount",
      formatColumnAmount(-receipt.discountPaise),
      cols,
    )) {
      push(row);
    }
  }
  if (receipt.servicePaise) {
    for (const row of labelValueLines(
      "Service charge",
      formatColumnAmount(receipt.servicePaise),
      cols,
    )) {
      push(row);
    }
  }
  if (receipt.packagingPaise) {
    for (const row of labelValueLines(
      "Packaging",
      formatColumnAmount(receipt.packagingPaise),
      cols,
    )) {
      push(row);
    }
  }

  const isIgst =
    receipt.igstPaise !== 0 &&
    receipt.cgstPaise === 0 &&
    receipt.sgstPaise === 0;
  const gstPaise = receipt.cgstPaise + receipt.sgstPaise;
  if (!isIgst && gstPaise !== 0) {
    for (const row of labelValueLines(
      gstCombinedLabel(rates),
      formatColumnAmount(gstPaise),
      cols,
    )) {
      push(row);
    }
  }
  if (receipt.igstPaise !== 0) {
    for (const row of labelValueLines(
      rates.igst ? `IGST (${rates.igst})` : "IGST",
      formatColumnAmount(receipt.igstPaise),
      cols,
    )) {
      push(row);
    }
  }
  if (receipt.roundOffPaise !== 0) {
    for (const row of labelValueLines(
      "Round off",
      formatColumnAmount(receipt.roundOffPaise),
      cols,
    )) {
      push(row);
    }
  }

  for (const row of labelValueLines(
    isProvisional ? "Amount due" : "Grand Total",
    rsAmount(receipt.totalPaise),
    cols,
  )) {
    push(row);
  }
  push(dash(cols));

  if (!isProvisional && receipt.payments.length > 0) {
    const methods = receipt.payments
      .map((payment) => paymentMethodName(payment.method))
      .join(", ");
    push(centerLine(`Payment: ${methods}`, cols));
    const hasCash = receipt.payments.some(
      (payment) => payment.method === "cash",
    );
    if (hasCash && cashTender && cashTender.changePaise > 0) {
      for (const row of labelValueLines(
        "Received",
        formatColumnAmount(cashTender.receivedPaise),
        cols,
      )) {
        push(row);
      }
      for (const row of labelValueLines(
        "Change",
        formatColumnAmount(cashTender.changePaise),
        cols,
      )) {
        push(row);
      }
    }
  }

  if (!isProvisional && receipt.loyalty) {
    for (const line of wrapWords(
      `Points earned ${receipt.loyalty.earnedPoints} - Balance ${receipt.loyalty.balancePoints}`,
      cols,
    )) {
      push(centerLine(line, cols));
    }
  }
  if (present(receipt.fssai)) {
    push(centerLine(`FSSAI Lic No. ${receipt.fssai}`, cols));
  }
  if (revision > 1) {
    for (const line of wrapWords(
      "Replaces all earlier prints of this bill",
      cols,
    )) {
      push(centerLine(line, cols));
    }
  }
  const thanksRaw = present(receipt.billFooter)
    ? receipt.billFooter
    : "Thank You, Visit Again.";
  if (containsTamil(thanksRaw)) {
    // Spooler rasters this marker; plain samples/tests use the ASCII fallback.
    push(tamilMarker(thanksRaw, "footer"));
  } else {
    for (const line of wrapWords(footerTextForSlip(thanksRaw), cols)) {
      push(centerLine(line, cols));
    }
  }
  if (PRODUCT_CREDIT) {
    for (const line of wrapWords(PRODUCT_CREDIT, cols)) {
      push(centerLine(line, cols));
    }
  }

  push("");
  push("");
  push("");
  push("");
  push("");
  push("");

  return lines.join("\n").trimEnd() + "\n";
}

/** Ruler + dashed line + short sample for Settings > Printer. */
export function formatPrinterTestSlip(cols = RECEIPT_COLS_80): string {
  const ruler = "1234567890".repeat(Math.ceil(cols / 10)).slice(0, cols);
  const sample: Receipt = {
    restaurantName: "Printer test",
    legalName: null,
    address: "80 mm roll - measure characters above",
    gstin: null,
    fssai: null,
    billId: "11111111-1111-4111-8111-1111111111b1",
    billNo: "TEST/000001",
    note: null,
    tableName: null,
    orderType: "takeaway",
    subtotalPaise: 10000,
    discountPaise: 0,
    roundOffPaise: 0,
    totalPaise: 10500,
    taxablePaise: 10000,
    cgstPaise: 250,
    sgstPaise: 250,
    igstPaise: 0,
    lines: [],
    payments: [
      {
        id: "11111111-1111-4111-8111-1111111111p1",
        method: "cash",
        amountPaise: 10500,
        providerPaymentId: null,
      },
    ],
    phone: null,
    billFooter: "If the ruler wraps, use fewer columns.",
    timeZone: "Asia/Kolkata",
    settledAt: new Date().toISOString(),
    cashierName: "Test",
    items: [
      {
        itemName: "Sample item",
        variantName: "Regular",
        addons: [],
        note: null,
        qty: 1,
        taxRateBp: 500,
        ratePaise: 10000,
        amountPaise: 10000,
      },
    ],
  };
  return [
    ruler,
    dash(cols),
    formatReceiptSlip(sample, { cols }).trimEnd(),
  ].join("\n");
}

/** Where the food goes: the table, or the room or takeaway without one. */
export function kotPlace(slip: {
  tableName: string | null;
  roomName?: string | null;
}): string {
  if (!slip.tableName) {
    return slip.roomName ?? "No table";
  }
  return slip.roomName === "Non-AC"
    ? `Table ${slip.tableName} (Non-AC)`
    : `Table ${slip.tableName}`;
}

export function formatKotSlip(
  slip: {
    kotNo: number;
    stationName: string;
    /** From the restaurant profile — same source as the bill header. */
    restaurantName: string;
    billNo: string;
    tableName: string | null;
    roomName?: string | null;
    note: string | null;
    /** added / cancel: what changed when the bill was edited before payment. */
    kind?: "order" | "added" | "cancel";
    /** Rev n of a revised bill: printed under the heading. */
    revisionNo?: number | null;
    lines: {
      qty: number;
      itemName: string;
      variantName: string;
      note: string | null;
    }[];
  },
  cols = RECEIPT_COLS_80,
  /** Printed above the ticket: this is not a new order. */
  heading?: "REPRINT" | "CANCELLED",
): string {
  const title =
    heading ??
    (slip.kind === "cancel"
      ? "CANCELLED"
      : slip.kind === "added"
        ? "ADDED"
        : undefined);
  const lines: string[] = [];
  const push = (line = "") => {
    if (line.startsWith("@@")) {
      lines.push(line);
      return;
    }
    lines.push(line.slice(0, cols));
  };
  const kotShop = slip.restaurantName.replace(/\s+/g, " ").trim();
  if (containsTamil(kotShop)) {
    // Same raster path as the bill — never Tamil UTF-8 as plain ESC/POS.
    push(tamilMarker(kotShop, "shop"));
  } else {
    const ascii = (asciiShopName(kotShop) ?? kotShop).toUpperCase();
    for (const line of wrapWords(ascii, cols)) {
      push(centerLine(line, cols));
    }
  }
  if (title) {
    push(centerLine(`*** ${title} ***`, cols));
  }
  if (slip.revisionNo && slip.revisionNo > 1) {
    push(centerLine(`REVISED (Rev ${slip.revisionNo})`, cols));
  }
  push(centerLine(`KOT ${slip.kotNo}`, cols));
  push(centerLine(slip.stationName, cols));
  push(dash(cols));
  // bill_no is the kitchen "order" id (the bill shows the same value).
  push(`Order: ${slip.billNo}`.slice(0, cols));
  push(kotPlace(slip).slice(0, cols));
  if (!slip.tableName || (slip.revisionNo ?? 0) > 1) {
    // Nothing else tells the kitchen whose food this is, and a revision's
    // slip must match the earlier ones. Printed large.
    push(`TOKEN ${billTokenNo(slip.billNo)}`.slice(0, cols));
  }
  push(dash(cols));
  for (const line of slip.lines) {
    const detail = [
      `${line.qty}x ${line.itemName}`,
      variantLabel(line.variantName),
      line.note ?? "",
    ]
      .filter(present)
      .join(", ");
    for (const wrapped of wrapWords(detail, cols)) {
      push(wrapped);
    }
  }
  if (present(slip.note)) {
    push(dash(cols));
    for (const wrapped of wrapWords(`Note ${slip.note}`, cols)) {
      push(wrapped);
    }
  }
  push("");
  push("");
  push("");
  push("");
  return lines.join("\n").trimEnd() + "\n";
}

/** Amount shown with a leading Rs. for thermal totals (no ₹ glyph). */
export function formatRsAmount(paise: number): string {
  return rsAmount(paise);
}

/** Re-export for tests that assert currency display helpers. */
export { formatRupees };
