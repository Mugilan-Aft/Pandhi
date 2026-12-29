/** Shapes the register parts share. Money is server paise only. */

export type CartLine = {
  key: string;
  variantId: string;
  addonIds: string[];
  qty: number;
  note: string;
  label: string;
  itemName: string;
  variantName: string;
  imageUrl: string | null;
};

export type SavedLine = {
  key: string;
  itemName: string;
  variantName: string;
  qty: number;
  note: string;
  /** Before discount and GST, from bill_lines.pre_tax_paise. */
  preTaxPaise: number;
  imageUrl: string | null;
};

export type SavedBill = {
  id: string;
  billNo: string;
  /** Server total for this open bill, including tax and round-off. */
  totalPaise: number;
  lines: SavedLine[];
};

export type { Quote, QuoteLine } from "@/lib/pos/read-quote";
