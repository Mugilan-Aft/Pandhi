# Printed bill diagnosis (Prompt A)

Measured against the live till path on 2026-12-05.

## Print path

1. `register.tsx` formats the bill with `formatReceiptSlip` (and each KOT with
   `formatKotSlip`) and calls `requestPrint({ text })` — no HTML scrape.
2. `POST /api/print/receipt` → `printSlipToDefaultPrinter` → ESC/POS bytes via
   Win32 `WritePrinter` (RAW) on the Windows default printer.
3. Browser `@media print` / Playwright PDF still use `receipt.css` +
   `@page { size: 80mm auto }`. The till path does **not** use that CSS.

### Why the 5 Dec 2026 16:55 photo looked wrong

Two independent failures, both proven:

1. **Stale build on the till.** The photo shows `TAX INVOICE`,
   `Item Qty Rate Amount`, `Powered by FreshTrack POS`, and `KOT 87` /
   `KOT 88` on the customer bill. Those strings exist only as *negative*
   assertions in this repo (`receipt-slip.test.ts`). `formatReceiptSlip`
   was introduced in `9b41f17` and remade Velvet in `102a69e`; PR #9 merged
   to `main` at 12:57 UTC (18:27 IST) — **after** the 16:55 IST photo. The
   till was still running a pre-`formatReceiptSlip` process.
2. **`Out-Printer` page layout.** Even with a correct 48-col slip,
   `Get-Content | Out-Printer` uses the Windows driver paper size/font. On
   A4/Letter that wraps at ~16 characters with wide margins — matching the
   photo. Fixed by switching to raw ESC/POS `WritePrinter`.

## Target layout (Brahmins-style)

- 80 mm roll, **48 characters** per line (standard ESC/POS Font A). If a printer fits fewer than **32**, wrap long item names.
- Centred shop header (name, address, `GST-…`); `Name:`; two-column meta (Date/Time/Cashier/Token / order type/Bill No.); `Item | Qty. | Price | Amount`; `Total Qty` + `Sub Total`; `Grand Total` as `Rs. …`; FSSAI + thank-you + `Powered by The Plot Infotech` (renamed from The Plot Tech).
- Tamil `bill_footer` is never sent as UTF-8 text: ESC/POS uses a GS v 0 raster (Noto Sans Tamil) with `Nandri! Meendum Varugha!` ASCII fallback.
- Content width = paper minus 4 mm margins each side for HTML/PDF.
- Bill text is formatted in `formatReceiptSlip` (monospace columns). KOTs print as **separate** jobs after the bill.
