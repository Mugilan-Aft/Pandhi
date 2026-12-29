import { describe, expect, it } from "vitest";

import {
  profileFieldErrors,
  restaurantProfileSchema,
  type RestaurantProfileInput,
} from "@/lib/restaurant/schema";

const valid: RestaurantProfileInput = {
  name: "Annamithra",
  legalName: "Annamithra",
  address: "12 Temple Street",
  phone: "+91 98765 43210",
  gstin: "33AABCU9603R1ZX",
  fssai: "12345678901234",
  billFooter: "Thank you! Visit again.",
};

describe("restaurantProfileSchema", () => {
  it("accepts a complete profile and empty optional fields", () => {
    expect(restaurantProfileSchema.safeParse(valid).success).toBe(true);
    expect(
      restaurantProfileSchema.safeParse({
        name: "Annamithra",
        legalName: "",
        address: "",
        phone: "",
        gstin: "",
        fssai: "",
        billFooter: "",
      }).success,
    ).toBe(true);
  });

  it("cleans GSTIN and FSSAI before checking them", () => {
    const parsed = restaurantProfileSchema.parse({
      ...valid,
      gstin: " 33aabcu9603r1zx ",
      fssai: "1234 5678 9012 34",
    });
    expect(parsed.gstin).toBe("33AABCU9603R1ZX");
    expect(parsed.fssai).toBe("12345678901234");
  });

  it("rejects a malformed GSTIN, FSSAI number, phone, or a blank name", () => {
    expect(
      profileFieldErrors({ ...valid, gstin: "NOT-A-GSTIN" }).gstin,
    ).toMatch(/GSTIN/);
    // The 14th character of a GSTIN is always Z.
    expect(
      profileFieldErrors({ ...valid, gstin: "33AABCU9603R1AX" }).gstin,
    ).toBeTruthy();
    expect(profileFieldErrors({ ...valid, fssai: "1234" }).fssai).toMatch(
      /FSSAI/,
    );
    expect(profileFieldErrors({ ...valid, phone: "call me" }).phone).toMatch(
      /mobile/,
    );
    expect(profileFieldErrors({ ...valid, name: "  " }).name).toMatch(/name/);
  });

  it("accepts an Indian 10-digit mobile, with or without +91", () => {
    for (const phone of [
      "9876543210",
      "+91 98765 43210",
      "+919876543210",
      "98765-43210",
    ]) {
      expect(restaurantProfileSchema.parse({ ...valid, phone }).phone).toBe(
        "9876543210",
      );
    }
  });

  it("rejects landlines, short numbers and other prefixes", () => {
    for (const phone of [
      "044 2345 6789",
      "98765 4321",
      "5876543210",
      "+1 98765 43210",
    ]) {
      expect(profileFieldErrors({ ...valid, phone }).phone).toMatch(/mobile/);
    }
  });

  it("reports no errors for a valid profile", () => {
    expect(profileFieldErrors(valid)).toEqual({});
  });
});
