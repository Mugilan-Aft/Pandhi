import { describe, expect, it } from "vitest";

import {
  areaOf,
  tablePlace,
  tableNameFromPath,
} from "../../../qr-menu-web/lib/place";

describe("the heading of the guest menu", () => {
  it("says the table, the room and its type once", () => {
    const at = (floorName: string | null, serviceMode: string) =>
      tablePlace({ tableName: "NA-4", floorName, area: areaOf(serviceMode) });
    expect(at("Non-AC Hall", "counter")).toBe("Table NA-4 · Non-AC Hall");
    expect(at("Yard", "counter")).toBe("Table NA-4 · Yard (Non-AC)");
    expect(at("Test floor", "table")).toBe("Table NA-4 · Test floor (AC)");
    expect(at("AC Hall", "table")).toBe("Table NA-4 · AC Hall");
    expect(at(null, "counter")).toBe("Table NA-4 · Non-AC");
  });
});

describe("tableNameFromPath", () => {
  it("reads a name with a space, a slash or Tamil letters", () => {
    for (const name of ["NON AC1", "T1", "A/2", "மேசை 4", "50%"]) {
      expect(tableNameFromPath(encodeURIComponent(name))).toBe(name);
    }
  });

  it("keeps a broken address as it is, so the table is not found", () => {
    expect(tableNameFromPath("50%")).toBe("50%");
  });
});
