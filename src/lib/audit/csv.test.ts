import { describe, expect, it } from "vitest";

import { auditCsv } from "@/lib/audit/csv";

describe("audit csv", () => {
  it("writes one amount per event and escapes quotes", () => {
    const csv = auditCsv([
      {
        at: "2026-11-24T10:00:00Z",
        actor: "Owner",
        action: "voided",
        reason: 'Guest said "no"',
        billNo: "HC/2026-27/000001",
        amountPaise: 15000,
      },
    ]);
    expect(csv).toContain("15000");
    expect(csv).toContain('""no""');
    expect(csv.split("\n")).toHaveLength(2);
  });
});
