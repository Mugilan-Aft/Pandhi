import { describe, expect, it } from "vitest";

import { nextChoiceIndex } from "@/lib/ui/choice-keys";

const enabled = [false, false, false, false];

describe("nextChoiceIndex", () => {
  it("moves right and down to the next option, wrapping at the end", () => {
    expect(nextChoiceIndex(enabled, 0, "ArrowRight")).toBe(1);
    expect(nextChoiceIndex(enabled, 2, "ArrowDown")).toBe(3);
    expect(nextChoiceIndex(enabled, 3, "ArrowRight")).toBe(0);
  });

  it("moves left and up to the previous option, wrapping at the start", () => {
    expect(nextChoiceIndex(enabled, 2, "ArrowLeft")).toBe(1);
    expect(nextChoiceIndex(enabled, 0, "ArrowUp")).toBe(3);
  });

  it("jumps to the first and last option with Home and End", () => {
    expect(nextChoiceIndex(enabled, 2, "Home")).toBe(0);
    expect(nextChoiceIndex(enabled, 1, "End")).toBe(3);
  });

  it("skips disabled options", () => {
    const disabled = [false, true, false, true];
    expect(nextChoiceIndex(disabled, 0, "ArrowRight")).toBe(2);
    expect(nextChoiceIndex(disabled, 2, "ArrowRight")).toBe(0);
    expect(nextChoiceIndex(disabled, 0, "ArrowLeft")).toBe(2);
    expect(nextChoiceIndex([true, false, false, true], 2, "End")).toBe(2);
    expect(nextChoiceIndex([true, false, false, true], 2, "Home")).toBe(1);
  });

  it("starts from the first option when nothing is selected", () => {
    expect(nextChoiceIndex(enabled, -1, "ArrowRight")).toBe(0);
    expect(nextChoiceIndex(enabled, -1, "ArrowLeft")).toBe(3);
  });

  it("ignores other keys and groups with nothing enabled", () => {
    expect(nextChoiceIndex(enabled, 1, "Enter")).toBeNull();
    expect(nextChoiceIndex([true, true], 0, "ArrowRight")).toBeNull();
  });
});
