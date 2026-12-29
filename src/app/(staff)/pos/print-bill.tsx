"use client";

import { browserStorageUrl } from "@/lib/storage/public-proxy";
import { PRODUCT_CREDIT } from "@/lib/brand";
import type { Receipt } from "@/lib/pos/actions";
import {
  billTokenNo,
  formatBillDateShort,
  formatBillTime,
  formatColumnAmount,
  gstRateLabels,
  paymentMethodName,
} from "@/lib/pos/receipt-format";
import type { CashTender } from "@/lib/pos/receipt-slip";
import { variantLabel } from "@/lib/menu/variant-label";

import "./receipt.css";

export type { CashTender };

const orderLabel: Record<string, string> = {
  dine_in: "Dine-in",
  takeaway: "Takeaway",
  delivery: "Delivery",
  aggregator: "Aggregator",
};

function present(value: string | null | undefined): value is string {
  return typeof value === "string" && value.trim().length > 0;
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

function TotalRow({
  label,
  value,
  className,
}: {
  label: string;
  value: string;
  className?: string;
}) {
  return (
    <>
      <span className={`receipt-totals-label ${className ?? ""}`.trim()}>
        {label}
      </span>
      <span className={`receipt-totals-value ${className ?? ""}`.trim()}>
        {value}
      </span>
    </>
  );
}

/**
 * The 80 mm bill (HTML / PDF), Brahmins-style: Item/Qty/Price/Amount,
 * Token No., Grand Total. The till prints formatReceiptSlip text.
 */
export function PrintBill({
  receipt,
  isPrinting,
  cashTender = null,
  isProvisional = false,
}: {
  receipt: Receipt;
  isPrinting: boolean;
  cashTender?: CashTender | null;
  /** Printed before payment: the amount due, and no payment lines. */
  isProvisional?: boolean;
}) {
  const items = receipt.items ?? [];
  const rates = gstRateLabels(items.map((item) => item.taxRateBp));
  const isIgst =
    receipt.igstPaise !== 0 &&
    receipt.cgstPaise === 0 &&
    receipt.sgstPaise === 0;
  const gstPaise = receipt.cgstPaise + receipt.sgstPaise;
  const showLegalName =
    present(receipt.legalName) &&
    receipt.legalName.trim() !== receipt.restaurantName.trim();
  const tz = receipt.timeZone ?? "Asia/Kolkata";
  const dateShort = present(receipt.settledAt)
    ? formatBillDateShort(receipt.settledAt, tz)
    : "";
  const timeText = present(receipt.settledAt)
    ? formatBillTime(receipt.settledAt, tz)
    : "";
  const paymentMethods = receipt.payments
    .map((payment) => paymentMethodName(payment.method))
    .join(", ");
  const hasCash = receipt.payments.some((payment) => payment.method === "cash");
  const gstLabel = rates.igst ? `SGST + CGST (${rates.igst})` : "SGST + CGST";
  const totalQty = items.reduce((sum, item) => sum + item.qty, 0);
  const token = billTokenNo(receipt.billNo);

  return (
    <article
      className={isPrinting ? "pos-print receipt" : "receipt"}
      aria-label={`Bill ${receipt.billNo}`}
    >
      <header className="receipt-head">
        {receipt.logoUrl ? (
          // Printed in black and white: thermal printers have no grey.
          // eslint-disable-next-line @next/next/no-img-element
          <img
            className="receipt-logo"
            src={browserStorageUrl(receipt.logoUrl)}
            alt=""
          />
        ) : null}
        <h2 className="receipt-name">{receipt.restaurantName}</h2>
        {showLegalName ? (
          <p className="receipt-small">{receipt.legalName}</p>
        ) : null}
        {present(receipt.address) ? (
          <p className="receipt-address">{receipt.address}</p>
        ) : null}
        {present(receipt.gstin) ? (
          <p className="receipt-small">GST-{receipt.gstin}</p>
        ) : null}
        {present(receipt.phone) ? (
          <p className="receipt-small">Ph {receipt.phone}</p>
        ) : null}
      </header>

      <hr className="receipt-rule" />

      <p className="receipt-name-line">
        <span className="receipt-meta-strong">Name:</span>{" "}
        {present(receipt.customerName) ? receipt.customerName : ""}
      </p>

      <hr className="receipt-rule" />

      <section className="receipt-meta-grid" aria-label="Bill details">
        <p>
          <span className="receipt-meta-strong">Date:</span> {dateShort}
        </p>
        <p className="receipt-meta-right">{orderTypeLabel(receipt)}</p>
        <p>
          <span className="receipt-meta-strong">Time:</span> {timeText}
        </p>
        <p className="receipt-meta-right" />
        <p>
          {present(receipt.cashierName) ? (
            <>
              <span className="receipt-meta-strong">Cashier:</span>{" "}
              {receipt.cashierName}
            </>
          ) : null}
        </p>
        <p className="receipt-meta-right" />
        <p className="receipt-meta-strong">Token No.: {token}</p>
        <p className="receipt-meta-right" />
        <p className="receipt-meta-span receipt-meta-strong">
          Bill No.: {receipt.billNo}
        </p>
        {(receipt.revisionNo ?? 1) > 1 ? (
          <p className="receipt-meta-span receipt-meta-strong">
            REVISED BILL (Rev {receipt.revisionNo})
          </p>
        ) : null}
        {present(receipt.customerPhone) ? (
          <p className="receipt-meta-span">
            <span className="receipt-meta-strong">Phone:</span>{" "}
            {receipt.customerPhone}
          </p>
        ) : null}
        {present(receipt.note) ? (
          <p className="receipt-meta-span">
            <span className="receipt-meta-strong">Note:</span> {receipt.note}
          </p>
        ) : null}
      </section>

      <hr className="receipt-rule" />

      <section className="receipt-items" aria-label="Items">
        <span className="receipt-items-head">
          <span>Item</span>
          <span>Qty.</span>
          <span>Price</span>
          <span>Amount</span>
        </span>
        {items.map((item, index) => {
          const detail = [
            variantLabel(item.variantName),
            ...item.addons.map((addon) => `+ ${addon}`),
            item.note ?? "",
          ]
            .filter(present)
            .join(", ");
          return (
            <span
              className="receipt-items-row"
              key={`${item.itemName}-${index}`}
            >
              <span className="receipt-item-name">{item.itemName}</span>
              <span className="receipt-item-num receipt-item-qty">
                {item.qty}
              </span>
              <span className="receipt-item-num receipt-item-rate">
                {formatColumnAmount(item.ratePaise)}
              </span>
              <span className="receipt-item-num">
                {formatColumnAmount(item.amountPaise)}
              </span>
              {detail ? <span className="receipt-detail">{detail}</span> : null}
            </span>
          );
        })}
      </section>

      <hr className="receipt-rule" />

      <section className="receipt-totals" aria-label="Totals">
        <TotalRow
          label={`Total Qty: ${totalQty}`}
          value={`Sub Total ${formatColumnAmount(receipt.subtotalPaise)}`}
        />
        {receipt.discountPaise !== 0 ? (
          <TotalRow
            label="Discount"
            value={formatColumnAmount(-receipt.discountPaise)}
          />
        ) : null}
        {receipt.servicePaise ? (
          <TotalRow
            label="Service charge"
            value={formatColumnAmount(receipt.servicePaise)}
          />
        ) : null}
        {receipt.packagingPaise ? (
          <TotalRow
            label="Packaging"
            value={formatColumnAmount(receipt.packagingPaise)}
          />
        ) : null}
        {!isIgst && gstPaise !== 0 ? (
          <TotalRow label={gstLabel} value={formatColumnAmount(gstPaise)} />
        ) : null}
        {receipt.igstPaise !== 0 ? (
          <TotalRow
            label={rates.igst ? `IGST (${rates.igst})` : "IGST"}
            value={formatColumnAmount(receipt.igstPaise)}
          />
        ) : null}
        {receipt.roundOffPaise !== 0 ? (
          <TotalRow
            label="Round off"
            value={formatColumnAmount(receipt.roundOffPaise)}
          />
        ) : null}
        <TotalRow
          label={isProvisional ? "Amount due" : "Grand Total"}
          value={`Rs. ${formatColumnAmount(receipt.totalPaise)}`}
          className="receipt-grand"
        />
      </section>

      <hr className="receipt-rule" />

      {!isProvisional && receipt.payments.length > 0 ? (
        <p className="receipt-payment-line">Payment: {paymentMethods}</p>
      ) : null}
      {!isProvisional && hasCash && cashTender && cashTender.changePaise > 0 ? (
        <section className="receipt-totals" aria-label="Cash tender">
          <TotalRow
            label="Received"
            value={formatColumnAmount(cashTender.receivedPaise)}
          />
          <TotalRow
            label="Change"
            value={formatColumnAmount(cashTender.changePaise)}
          />
        </section>
      ) : null}

      <footer className="receipt-foot">
        {!isProvisional && receipt.loyalty ? (
          <p>
            Points earned {receipt.loyalty.earnedPoints} - Balance{" "}
            {receipt.loyalty.balancePoints}
          </p>
        ) : null}
        {present(receipt.fssai) ? (
          <p className="receipt-small">FSSAI Lic No. {receipt.fssai}</p>
        ) : null}
        {(receipt.revisionNo ?? 1) > 1 ? (
          <p>Replaces all earlier prints of this bill</p>
        ) : null}
        <p>
          {present(receipt.billFooter)
            ? receipt.billFooter
            : "Thank You, Visit Again."}
        </p>
        {PRODUCT_CREDIT ? (
          <p className="receipt-brand">{PRODUCT_CREDIT}</p>
        ) : null}
      </footer>
    </article>
  );
}
