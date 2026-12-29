import { describe, expect, it } from "vitest";

import { allStaffRoles, type StaffRole } from "@/lib/auth/nav";
import {
  blockReason,
  canInstallUpdates,
  parseSnooze,
  progressText,
  SNOOZE_MS,
  updateView,
  type UpdateStatus,
} from "@/lib/desktop/update-policy";

const now = Date.UTC(2026, 11, 11, 10);

function status(overrides: Partial<UpdateStatus> = {}): UpdateStatus {
  return {
    enabled: true,
    available: true,
    version: "0.7.0",
    currentVersion: "0.6.0",
    notes: "Faster printing",
    mandatory: false,
    requiredSchema: 1,
    liveSchema: 1,
    compatible: true,
    installing: false,
    ...overrides,
  };
}

describe("who sees what", () => {
  it("offers the install only to owners and managers", () => {
    const installers = allStaffRoles.filter(canInstallUpdates);
    expect(installers).toEqual(["owner", "manager"]);
  });

  it("never gives any other role the dialog, even for a mandatory release", () => {
    for (const role of allStaffRoles.filter((r) => !canInstallUpdates(r))) {
      expect(
        updateView({ role, status: status(), snooze: null, now }).kind,
      ).toBe("none");
      expect(
        updateView({
          role,
          status: status({ mandatory: true }),
          snooze: null,
          now,
        }),
      ).toEqual({ kind: "ask-admin", version: "0.7.0" });
    }
  });

  it("shows owners and managers the dialog", () => {
    for (const role of ["owner", "manager"] as StaffRole[]) {
      expect(updateView({ role, status: status(), snooze: null, now })).toEqual(
        {
          kind: "dialog",
          version: "0.7.0",
        },
      );
    }
  });

  it("shows nothing without an available, compatible update in an updater build", () => {
    for (const s of [
      null,
      status({ enabled: false }),
      status({ available: false, version: null }),
      status({ compatible: false, requiredSchema: 2 }),
    ]) {
      expect(
        updateView({ role: "owner", status: s, snooze: null, now }).kind,
      ).toBe("none");
      expect(
        updateView({
          role: "cashier",
          status: s && { ...s, mandatory: true },
          snooze: null,
          now,
        }).kind,
      ).toBe("none");
    }
  });
});

describe("Later", () => {
  it("hides the dialog for 24 hours for that version only", () => {
    const snooze = { version: "0.7.0", until: now + SNOOZE_MS };
    expect(
      updateView({ role: "owner", status: status(), snooze, now }).kind,
    ).toBe("none");
    expect(
      updateView({
        role: "owner",
        status: status(),
        snooze,
        now: now + SNOOZE_MS,
      }).kind,
    ).toBe("dialog");
    expect(
      updateView({
        role: "owner",
        status: status({ version: "0.7.1" }),
        snooze,
        now,
      }).kind,
    ).toBe("dialog");
  });

  it("reads only a well-formed snooze", () => {
    expect(parseSnooze('{"version":"0.7.0","until":5}')).toEqual({
      version: "0.7.0",
      until: 5,
    });
    expect(parseSnooze("not json")).toBeNull();
    expect(parseSnooze('{"version":7}')).toBeNull();
    expect(parseSnooze(null)).toBeNull();
  });
});

describe("Update now", () => {
  it("may run when nothing is in progress", () => {
    expect(blockReason([])).toBeNull();
  });

  it("says in words what is in the way", () => {
    expect(blockReason(["payment"])).toMatch(/a payment is open/);
    expect(blockReason(["printing"])).toMatch(/a bill or KOT is printing/);
    expect(blockReason(["cart"])).toMatch(/not billed yet/);
    expect(blockReason(["payment", "printing", "cart"])).toMatch(
      /a payment is open, a bill or KOT is printing and your cart/,
    );
  });

  it("describes the download and the install", () => {
    expect(
      progressText({
        phase: "downloading",
        downloaded: 5 * 1024 * 1024,
        total: 40 * 1024 * 1024,
      }),
    ).toBe("Downloading 5.0 of 40.0 MB");
    expect(
      progressText({
        phase: "downloading",
        downloaded: 1024 * 1024,
        total: null,
      }),
    ).toBe("Downloading 1.0 MB");
    expect(progressText({ phase: "installing" })).toMatch(/Installing/);
  });
});
