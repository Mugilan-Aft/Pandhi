import { describe, expect, it } from "vitest";

import {
  paymentTermsLabel,
  purchaseOrderStatusLabel,
  readPurchaseOrder,
  readPurchasingSnapshot,
} from "@/lib/purchasing/schema";

const vendorId = "11111111-1111-4111-8111-11111111f401";
const itemId = "11111111-1111-4111-8111-11111111f302";
const orderId = "11111111-1111-4111-8111-11111111f421";
const lineId = "11111111-1111-4111-8111-11111111f431";

const snapshot = {
  vendors: [
    {
      id: vendorId,
      name: "Harbour Dairy",
      gstin: "29AABCH1234A1Z5",
      paymentTermsDays: 7,
      active: true,
      contactName: "Asha Rao",
      phone: "9000000101",
      email: "orders@harbour-dairy.example.test",
    },
  ],
  items: [{ id: itemId, name: "House coffee", purchaseUnit: "g" }],
  orders: [
    {
      id: orderId,
      poNo: "HC-PO-0001",
      vendorId,
      vendorName: "Harbour Dairy",
      status: "closed",
      totalPaise: 20000,
      orderedOn: "2026-11-24",
    },
  ],
  openLines: [],
  receipts: [
    {
      id: "11111111-1111-4111-8111-11111111f441",
      grnNo: "HC-GRN-0001",
      poNo: "HC-PO-0001",
      vendorName: "Harbour Dairy",
      totalPaise: 20000,
    },
  ],
  returnLines: [],
  history: [
    {
      id: "11111111-1111-4111-8111-11111111f461",
      vendorId,
      vendorName: "Harbour Dairy",
      itemName: "House coffee",
      unitCostPaise: 200,
      qty: "100",
      kind: "receipt",
      recordedOn: "2026-11-24",
    },
  ],
  returns: [
    {
      id: "11111111-1111-4111-8111-11111111f471",
      grnNo: "HC-GRN-0001",
      itemName: "House coffee",
      qty: "1",
      costPaise: 200,
      reason: "Seed return",
    },
  ],
};

describe("readPurchasingSnapshot", () => {
  it("reads a server snapshot", () => {
    expect(readPurchasingSnapshot(snapshot)?.orders[0]?.poNo).toBe(
      "HC-PO-0001",
    );
  });

  it("rejects a snapshot that adds a client total", () => {
    expect(
      readPurchasingSnapshot({ ...snapshot, clientTotalPaise: 1 }),
    ).toBeNull();
  });
});

describe("readPurchaseOrder", () => {
  it("reads a print document", () => {
    const document = readPurchaseOrder({
      id: orderId,
      restaurantName: "Annamithra",
      legalName: "Annamithra",
      address: "1 Temple Street",
      gstin: "33AABCU9603R1ZX",
      poNo: "HC-PO-0001",
      status: "closed",
      orderedOn: "2026-11-24",
      paymentTermsDays: 7,
      vendorName: "Harbour Dairy",
      vendorGstin: "29AABCH1234A1Z5",
      contactName: "Asha Rao",
      phone: "9000000101",
      email: "orders@harbour-dairy.example.test",
      notes: "Opening purchase",
      totalPaise: 20000,
      lines: [
        {
          lineId,
          itemId,
          itemName: "House coffee",
          qty: "100",
          receivedQty: "100",
          purchaseUnit: "g",
          unitCostPaise: 200,
          lineTotalPaise: 20000,
        },
      ],
    });
    expect(document?.totalPaise).toBe(20000);
    expect(purchaseOrderStatusLabel[document?.status ?? "draft"]).toBe(
      "Closed",
    );
  });
});

describe("paymentTermsLabel", () => {
  it("names due on receipt and net days", () => {
    expect(paymentTermsLabel(0)).toBe("Due on receipt");
    expect(paymentTermsLabel(7)).toBe("Net 7");
  });
});
