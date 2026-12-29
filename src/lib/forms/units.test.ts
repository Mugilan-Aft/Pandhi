import { describe, expect, it } from "vitest";

import {
  formatPercent,
  formatRupeesInput,
  formatTime,
  parsePercent,
  parseRupees,
  parseTime,
} from "@/lib/forms/units";

describe("parseRupees", () => {
  it("converts rupees to paise", () => {
    expect(parseRupees("120")).toBe(12000);
    expect(parseRupees("120.00")).toBe(12000);
    expect(parseRupees("0.5")).toBe(50);
    expect(parseRupees("  12.3  ")).toBe(1230);
  });

  it("rounds extra decimals half up", () => {
    expect(parseRupees("120.005")).toBe(12001);
    expect(parseRupees("120.004")).toBe(12000);
    expect(parseRupees("12.995")).toBe(1300);
  });

  it("rejects invalid money", () => {
    expect(parseRupees("")).toBeNull();
    expect(parseRupees("-10")).toBeNull();
    expect(parseRupees("₹120")).toBeNull();
    expect(parseRupees("12.")).toBeNull();
    expect(parseRupees("abc")).toBeNull();
  });
});

describe("formatRupeesInput", () => {
  it("shows stored paise as a 2-decimal rupee string", () => {
    expect(formatRupeesInput(12000)).toBe("120.00");
    expect(formatRupeesInput(50)).toBe("0.50");
    expect(formatRupeesInput(0)).toBe("0.00");
  });
});

describe("parsePercent", () => {
  it("converts percent to basis points", () => {
    expect(parsePercent("0")).toBe(0);
    expect(parsePercent("5")).toBe(500);
    expect(parsePercent("18.5")).toBe(1850);
    expect(parsePercent("100")).toBe(10000);
  });

  it("rounds extra decimals half up", () => {
    expect(parsePercent("12.345")).toBe(1235);
    expect(parsePercent("12.344")).toBe(1234);
    expect(parsePercent("99.999")).toBe(10000);
  });

  it("rejects invalid percents", () => {
    expect(parsePercent("")).toBeNull();
    expect(parsePercent("-1")).toBeNull();
    expect(parsePercent("100.01")).toBeNull();
    expect(parsePercent("12%")).toBeNull();
    expect(parsePercent("abc")).toBeNull();
  });
});

describe("formatPercent", () => {
  it("shows stored basis points as a percent", () => {
    expect(formatPercent(1800)).toBe("18.00");
    expect(formatPercent(500)).toBe("5.00");
    expect(formatPercent(0)).toBe("0.00");
  });
});

describe("parseTime", () => {
  it("converts HH:MM to minutes from midnight", () => {
    expect(parseTime("00:00")).toBe(0);
    expect(parseTime("09:30")).toBe(570);
    expect(parseTime("23:59")).toBe(1439);
  });

  it("rejects invalid times", () => {
    expect(parseTime("")).toBeNull();
    expect(parseTime("9:30")).toBeNull();
    expect(parseTime("24:00")).toBeNull();
    expect(parseTime("12:60")).toBeNull();
    expect(parseTime("12:30:00")).toBeNull();
    expect(parseTime("noon")).toBeNull();
  });
});

describe("formatTime", () => {
  it("shows stored minutes as HH:MM", () => {
    expect(formatTime(0)).toBe("00:00");
    expect(formatTime(570)).toBe("09:30");
    expect(formatTime(1439)).toBe("23:59");
  });
});
