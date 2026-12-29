/**
 * The bill quote returned by preview_bill. Every number is computed in
 * Postgres; the POS only reads it.
 */
export type QuoteLine = {
  kind: string;
  item_name: string;
  variant_name: string;
  qty: number;
  /** Item lines only: amount before discount and GST. Item lines add up to subtotal_paise. */
  pre_tax_paise?: number;
  line_total_paise: number;
};

export type Quote = {
  subtotal_paise: number;
  discount_paise: number;
  round_off_paise: number;
  total_paise: number;
  tax_breakup: {
    taxable_paise: number;
    cgst_paise: number;
    sgst_paise: number;
    igst_paise: number;
  };
  lines: QuoteLine[];
};

/** Accept a preview_bill result only if it has what the POS shows. */
export function readQuote(value: unknown): Quote | null {
  if (!value || typeof value !== "object") {
    return null;
  }
  const quote = value as Quote;
  if (
    typeof quote.total_paise !== "number" ||
    !quote.tax_breakup ||
    !Array.isArray(quote.lines)
  ) {
    return null;
  }
  const itemsHavePreTax = quote.lines.every(
    (line) => line.kind !== "item" || typeof line.pre_tax_paise === "number",
  );
  return itemsHavePreTax ? quote : null;
}
