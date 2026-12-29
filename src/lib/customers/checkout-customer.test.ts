import { describe, expect, it } from "vitest";

import {
  cleanPhoneInput,
  customerFieldState,
  customerSearchQuery,
} from "@/lib/customers/checkout-customer";

const silver = {
  name: "Tharun",
  phone: "9994893511",
  tierName: "Silver",
  points: 1056,
};

describe("customerFieldState", () => {
  it("is empty when both fields are empty", () => {
    expect(
      customerFieldState({ name: "", phone: "", selected: null, matches: 0 }),
    ).toEqual({ kind: "none", message: null, canComplete: true });
  });

  it("shows tier and points for a chosen customer", () => {
    expect(
      customerFieldState({
        name: "Tharun",
        phone: "9994893511",
        selected: silver,
        matches: 1,
      }),
    ).toEqual({
      kind: "existing",
      message: "Silver · 1,056 pts",
      canComplete: true,
    });
    expect(
      customerFieldState({
        name: "A",
        phone: "9000000001",
        selected: { ...silver, tierName: null, points: 0 },
        matches: 1,
      }).message,
    ).toBe("No tier · 0 pts");
  });

  it("says a new customer will be saved when a valid phone has no match", () => {
    expect(
      customerFieldState({
        name: "Priya",
        phone: "9876543210",
        selected: null,
        matches: 0,
      }),
    ).toEqual({
      kind: "new",
      message: "New customer will be saved with this bill",
      canComplete: true,
    });
  });

  it("asks to pick from matches when a valid phone has some", () => {
    expect(
      customerFieldState({
        name: "",
        phone: "9876543210",
        selected: null,
        matches: 2,
      }).message,
    ).toBe("Pick a match below, or this number is saved as a new customer");
  });

  it("blocks Complete for a phone that is not a 10-digit mobile", () => {
    for (const phone of ["98765", "1234567890", "98765432101"]) {
      expect(
        customerFieldState({ name: "", phone, selected: null, matches: 0 }),
      ).toEqual({
        kind: "invalid",
        message: "Enter a 10-digit mobile number, or clear the phone",
        canComplete: false,
      });
    }
  });

  it("keeps a name without a phone off the bill but lets it complete", () => {
    expect(
      customerFieldState({
        name: "Walk-in",
        phone: "",
        selected: null,
        matches: 0,
      }),
    ).toEqual({
      kind: "name_only",
      message: "Add a phone number to save this customer",
      canComplete: true,
    });
  });
});

describe("cleanPhoneInput", () => {
  it("keeps up to 10 digits", () => {
    expect(cleanPhoneInput("98765-43210 9")).toBe("9876543210");
    expect(cleanPhoneInput("+91 ab")).toBe("91");
  });
});

describe("customerSearchQuery", () => {
  it("searches by phone from 3 digits, else by name from 2 letters", () => {
    expect(customerSearchQuery("", "987")).toBe("987");
    expect(customerSearchQuery("Pri", "98")).toBe("Pri");
    expect(customerSearchQuery("P", "98")).toBeNull();
    expect(customerSearchQuery("  ", "")).toBeNull();
  });
});
