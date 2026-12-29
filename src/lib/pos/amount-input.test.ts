import { describe, expect, it } from "vitest";

import {
  amountKeyFromEvent,
  amountToPaise,
  applyAmountKey,
  isNumpadWithNumLockOff,
} from "@/lib/pos/amount-input";

const type = (keys: string[], start = "") =>
  keys.reduce((text, key) => applyAmountKey(text, key), start);

describe("applyAmountKey", () => {
  it("types digits and one decimal point with at most two places", () => {
    expect(type(["1", "2", ".", "5", "0", "9"])).toBe("12.50");
    expect(type(["1", ".", "."])).toBe("1.");
  });

  it("starts a bare point as 0.", () => {
    expect(type([".", "5"])).toBe("0.5");
  });

  it("does not keep leading zeros", () => {
    expect(type(["0", "0", "7"])).toBe("7");
    expect(type(["0", ".", "5"])).toBe("0.5");
  });

  it("stops at seven whole digits", () => {
    expect(type(["1", "2", "3", "4", "5", "6", "7", "8"])).toBe("1234567");
  });

  it("deletes the last character and clears", () => {
    expect(type(["backspace"], "12.5")).toBe("12.");
    expect(type(["backspace"], "")).toBe("");
    expect(type(["clear"], "12.5")).toBe("");
  });

  it("ignores anything else", () => {
    expect(type(["a", "-", "e"], "4")).toBe("4");
  });
});

describe("amountToPaise", () => {
  it("parses the string without floats", () => {
    expect(amountToPaise("12.50")).toBe(1250);
    expect(amountToPaise("12.")).toBe(1200);
    expect(amountToPaise("0.05")).toBe(5);
    expect(amountToPaise("")).toBeNull();
  });
});

describe("amountKeyFromEvent", () => {
  it("maps top-row and numpad keys", () => {
    expect(amountKeyFromEvent({ key: "7", code: "Digit7" })).toBe("7");
    expect(amountKeyFromEvent({ key: "7", code: "Numpad7" })).toBe("7");
    expect(amountKeyFromEvent({ key: ".", code: "NumpadDecimal" })).toBe(".");
    expect(amountKeyFromEvent({ key: ",", code: "NumpadDecimal" })).toBe(".");
    expect(amountKeyFromEvent({ key: "Decimal", code: "NumpadDecimal" })).toBe(
      ".",
    );
    expect(amountKeyFromEvent({ key: "Backspace", code: "Backspace" })).toBe(
      "backspace",
    );
    expect(amountKeyFromEvent({ key: "Delete", code: "Delete" })).toBe("clear");
    expect(amountKeyFromEvent({ key: "a", code: "KeyA" })).toBeNull();
    expect(
      amountKeyFromEvent({ key: "Enter", code: "NumpadEnter" }),
    ).toBeNull();
  });
});

describe("isNumpadWithNumLockOff", () => {
  it("spots numpad keys that arrive as navigation keys", () => {
    expect(isNumpadWithNumLockOff({ code: "Numpad1", key: "End" })).toBe(true);
    expect(isNumpadWithNumLockOff({ code: "Numpad5", key: "Clear" })).toBe(
      true,
    );
    expect(
      isNumpadWithNumLockOff({ code: "NumpadDecimal", key: "Delete" }),
    ).toBe(true);
  });

  it("is quiet for real digits, the point, and other keys", () => {
    expect(isNumpadWithNumLockOff({ code: "Numpad1", key: "1" })).toBe(false);
    expect(isNumpadWithNumLockOff({ code: "NumpadDecimal", key: "." })).toBe(
      false,
    );
    expect(isNumpadWithNumLockOff({ code: "NumpadDecimal", key: "," })).toBe(
      false,
    );
    expect(isNumpadWithNumLockOff({ code: "Digit1", key: "1" })).toBe(false);
    expect(isNumpadWithNumLockOff({ code: "NumpadEnter", key: "Enter" })).toBe(
      false,
    );
  });
});
