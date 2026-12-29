import { describe, expect, it } from "vitest";

import {
  adjustLoyaltyPointsSchema,
  confirmCustomerCodeSchema,
  consentLabel,
  createCustomerSchema,
  customerProfileSchema,
  deleteCustomerDataSchema,
  deleteMistakenCustomerSchema,
  enrolCustomerSchema,
  formatCompactCustomerLine,
  issuedCodeSchema,
  loyaltyProgramSchema,
  membershipTierSchema,
  mergeCustomersSchema,
  normalizeIndianMobile,
  readCustomerCard,
  readCustomerDirectory,
  searchCustomersSchema,
  newCustomerPrefill,
  CASHBACK_WARNING_BASIS_POINTS,
  cashbackBasisPoints,
  filterCustomers,
  isSystemCustomer,
} from "@/lib/customers/schema";

const customerId = "11111111-1111-4111-8111-11111111c001";
const tierId = "11111111-1111-4111-8111-11111111c101";
const restaurantId = "11111111-1111-4111-8111-111111111111";

const card = {
  id: customerId,
  name: "Harbour guest",
  phone: "9000000001",
  birthday: null,
  anniversary: null,
  serviceMessages: false,
  serviceConsentAt: null,
  serviceConsentMethod: null,
  marketing: true,
  marketingConsentAt: "2026-11-25T00:00:00+00:00",
  marketingConsentMethod: "staff_register",
  notes: null,
  visitCount: 1,
  lifetimeSpendPaise: 0,
  lastVisitOn: "2026-11-24",
  points: 1,
  pointsValuePaise: 100,
  tierName: "Gold",
  phoneVerified: false,
  deleted: false,
};

describe("customer directory and loyalty schemas", () => {
  it("reads a Gold member card and rejects a client-computed balance", () => {
    expect(readCustomerCard(card)?.tierName).toBe("Gold");
    expect(readCustomerCard({ ...card, balance: 1 })).toBeNull();
  });

  it("maps every consent method to a human-readable label", () => {
    expect(consentLabel("staff_register")).toBe("Told a staff member");
    expect(consentLabel("customer_link")).toBe("Customer link");
    expect(consentLabel("import")).toBe("Imported");
    expect(consentLabel("paper")).toBe("Paper form");
    expect(consentLabel(null)).toBe("Not recorded");
  });

  it("reads the loyalty program and tier cap from the server", () => {
    const directory = readCustomerDirectory({
      program: {
        earnSpendPaise: 100,
        redeemValuePaise: 100,
        expiryDays: 365,
        active: true,
      },
      tiers: [
        {
          id: tierId,
          name: "Gold",
          rank: 10,
          percent: 10,
          percentBp: 1000,
          capPaise: 5000,
          perks: "Birthday dessert",
          minLifetimeSpendPaise: null,
          validityDays: null,
          active: true,
        },
      ],
      customers: [card],
    });
    expect(directory?.tiers[0]?.capPaise).toBe(5000);
    expect(directory?.customers[0]?.points).toBe(1);
  });

  it("validates loyalty program earn/redeem rates and expiry bounds", () => {
    expect(
      loyaltyProgramSchema.safeParse({
        earnSpendPaise: 10000,
        redeemValuePaise: 100,
        expiryDays: 365,
        active: true,
      }).success,
    ).toBe(true);
    expect(
      loyaltyProgramSchema.safeParse({
        earnSpendPaise: 0,
        redeemValuePaise: 100,
        expiryDays: null,
        active: true,
      }).success,
    ).toBe(false);
    expect(
      loyaltyProgramSchema.safeParse({
        earnSpendPaise: 10000,
        redeemValuePaise: -1,
        expiryDays: null,
        active: true,
      }).success,
    ).toBe(false);
    expect(
      loyaltyProgramSchema.safeParse({
        earnSpendPaise: 10000,
        redeemValuePaise: 100,
        expiryDays: 3651,
        active: true,
      }).success,
    ).toBe(false);
  });

  it("validates membership tiers, enrolment dates, and loyalty point adjustments", () => {
    expect(
      membershipTierSchema.safeParse({
        tierId: null,
        name: "Platinum",
        rank: 20,
        percent: 15,
        capPaise: 25000,
        perks: "Priority seating",
        minLifetimeSpendPaise: 500000,
        validityDays: 365,
        active: true,
      }).success,
    ).toBe(true);
    expect(
      membershipTierSchema.safeParse({
        tierId: null,
        name: "Bad",
        rank: 1,
        percent: 101,
        capPaise: 0,
        perks: "",
        minLifetimeSpendPaise: null,
        validityDays: null,
        active: true,
      }).success,
    ).toBe(false);
    expect(
      enrolCustomerSchema.safeParse({
        customerId,
        tierId,
        validFrom: "2026-11-25",
        validUntil: null,
      }).success,
    ).toBe(true);
    expect(
      enrolCustomerSchema.safeParse({
        customerId,
        tierId,
        validFrom: "25-11-2026",
        validUntil: null,
      }).success,
    ).toBe(false);
    expect(
      adjustLoyaltyPointsSchema.safeParse({
        customerId,
        points: -50,
        reason: "Comp adjustment",
      }).success,
    ).toBe(true);
    expect(
      adjustLoyaltyPointsSchema.safeParse({
        customerId,
        points: 1000001,
        reason: "Too many",
      }).success,
    ).toBe(false);
    expect(
      adjustLoyaltyPointsSchema.safeParse({
        customerId,
        points: 10,
        reason: "   ",
      }).success,
    ).toBe(false);
  });

  it("validates customer profile, deletion, and OTP verification schemas", () => {
    expect(
      customerProfileSchema.safeParse({
        customerId,
        name: "Harbour guest",
        phone: "9000000001",
        birthday: "1992-04-10",
        anniversary: "",
        serviceMessages: true,
        marketing: false,
        notes: "Window seat",
      }).success,
    ).toBe(true);
    expect(
      deleteCustomerDataSchema.safeParse({
        customerId,
        phone: "9000000001",
      }).success,
    ).toBe(true);
    expect(
      confirmCustomerCodeSchema.safeParse({ customerId, code: "123456" })
        .success,
    ).toBe(true);
    expect(
      confirmCustomerCodeSchema.safeParse({ customerId, code: "12345" })
        .success,
    ).toBe(false);
    expect(
      issuedCodeSchema.safeParse({
        code: "123456",
        phone: "9000000001",
        restaurantId,
      }).success,
    ).toBe(true);
  });

  it("validates 10-digit Indian mobiles, search/create/merge/delete schemas, and compact cart line", () => {
    expect(normalizeIndianMobile("9994893511")).toBe("9994893511");
    expect(normalizeIndianMobile("61234 56789")).toBe("6123456789");
    expect(normalizeIndianMobile("5123456789")).toBeNull();
    expect(normalizeIndianMobile("919994893511")).toBeNull();
    expect(normalizeIndianMobile("999489")).toBeNull();

    expect(
      formatCompactCustomerLine({
        name: "Tharun",
        phone: "9994893511",
        tierName: "Silver",
        points: 1056,
      }),
    ).toBe("Tharun · 9994893511 · Silver · 1,056 pts");

    expect(
      formatCompactCustomerLine({
        name: "Walk in",
        phone: "9876543210",
        tierName: null,
        points: 0,
      }),
    ).toBe("Walk in · 9876543210 · 0 pts");

    expect(searchCustomersSchema.safeParse({ query: "Tharun" }).success).toBe(
      true,
    );
    expect(
      createCustomerSchema.safeParse({ name: "Tharun", phone: "9994893511" })
        .success,
    ).toBe(true);
    expect(
      mergeCustomersSchema.safeParse({
        sourceId: customerId,
        targetId: "11111111-1111-4111-8111-11111111c002",
      }).success,
    ).toBe(true);
    expect(deleteMistakenCustomerSchema.safeParse({ customerId }).success).toBe(
      true,
    );
  });
});

describe("newCustomerPrefill", () => {
  it("puts typed digits in the phone field", () => {
    expect(newCustomerPrefill(" 98765 43210 ")).toEqual({
      name: "",
      phone: "9876543210",
    });
  });

  it("puts typed words in the name field", () => {
    expect(newCustomerPrefill("  Priya ")).toEqual({
      name: "Priya",
      phone: "",
    });
  });
});

describe("customers list helpers", () => {
  const people = [
    { name: "Harbour guest", phone: "9000000001" },
    { name: "Counter guest", phone: "9000000002" },
    { name: "Tharun", phone: "9994893511" },
    { name: "Meera", phone: null },
  ];

  it("leaves out the seeded walk-in guests", () => {
    expect(isSystemCustomer({ phone: "9000000002" })).toBe(true);
    expect(isSystemCustomer({ phone: "9994893511" })).toBe(false);
    expect(filterCustomers(people, "").map((p) => p.name)).toEqual([
      "Tharun",
      "Meera",
    ]);
  });

  it("finds a customer by part of the name or the phone", () => {
    expect(filterCustomers(people, "thar").map((p) => p.name)).toEqual([
      "Tharun",
    ]);
    expect(filterCustomers(people, "4893").map((p) => p.name)).toEqual([
      "Tharun",
    ]);
    expect(filterCustomers(people, "guest")).toEqual([]);
  });

  it("works out the cashback a loyalty program gives", () => {
    // Rs 1 per point earned, a point worth Rs 1: everything comes back.
    expect(
      cashbackBasisPoints({ earnSpendPaise: 100, redeemValuePaise: 100 }),
    ).toBe(10000);
    // Rs 100 per point, a point worth Rs 5: 5% back.
    expect(
      cashbackBasisPoints({ earnSpendPaise: 10000, redeemValuePaise: 500 }),
    ).toBe(500);
    expect(CASHBACK_WARNING_BASIS_POINTS).toBe(2000);
  });
});
