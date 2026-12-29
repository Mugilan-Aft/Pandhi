import { describe, expect, it } from "vitest";

import {
  displayDate,
  displayRange,
  presetRange,
} from "@/lib/reports/date-range";

describe("report date ranges", () => {
  it("counts presets from the business date", () => {
    expect(presetRange("today", "2026-12-03")).toEqual({
      start: "2026-12-03",
      end: "2026-12-03",
    });
    expect(presetRange("yesterday", "2026-12-01")).toEqual({
      start: "2026-11-30",
      end: "2026-11-30",
    });
    expect(presetRange("last7", "2026-12-03")).toEqual({
      start: "2026-11-27",
      end: "2026-12-03",
    });
    expect(presetRange("thisMonth", "2026-12-03")).toEqual({
      start: "2026-12-01",
      end: "2026-12-03",
    });
  });

  it("crosses a year boundary", () => {
    expect(presetRange("yesterday", "2027-01-01").start).toBe("2026-12-31");
  });

  it("shows dates as DD/MM/YYYY", () => {
    expect(displayDate("2026-12-03")).toBe("03/12/2026");
    expect(displayRange({ start: "2026-12-03", end: "2026-12-03" })).toBe(
      "03/12/2026",
    );
    expect(displayRange({ start: "2026-11-27", end: "2026-12-03" })).toBe(
      "27/11/2026 to 03/12/2026",
    );
  });
});
