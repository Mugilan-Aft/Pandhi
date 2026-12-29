import { readdirSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

import { describe, expect, it } from "vitest";

import {
  checkSchema,
  releaseFitsDatabase,
  REQUIRED_SCHEMA,
} from "@/lib/schema-version";

const migrations = resolve(__dirname, "../../db/migrations");

/** The schema versions the migrations record, in file order. */
function recordedVersions(): number[] {
  const versions: number[] = [];
  for (const file of readdirSync(migrations).sort()) {
    const sql = readFileSync(resolve(migrations, file), "utf8");
    const pattern =
      /insert\s+into\s+app\.schema_version_log\s*\(\s*version\s*,\s*migration\s*\)\s*values\s*\(\s*(\d+)\s*,\s*'([^']+)'/gi;
    for (const match of sql.matchAll(pattern)) {
      versions.push(Number(match[1]));
      expect(match[2], `${file} records its own name`).toBe(file);
    }
  }
  return versions;
}

describe("REQUIRED_SCHEMA", () => {
  it("equals the highest version a migration records", () => {
    const versions = recordedVersions();
    expect(versions.length).toBeGreaterThan(0);
    expect(REQUIRED_SCHEMA).toBe(Math.max(...versions));
  });

  it("is recorded once per version, rising with the file order", () => {
    const versions = recordedVersions();
    expect(new Set(versions).size).toBe(versions.length);
    expect([...versions].sort((a, b) => a - b)).toEqual(versions);
  });
});

describe("checkSchema", () => {
  it("runs on the same or a newer database", () => {
    expect(checkSchema(3, 3).state).toBe("ok");
    expect(checkSchema(4, 3).state).toBe("ok");
  });

  it("stops on an older database", () => {
    expect(checkSchema(2, 3)).toEqual({
      state: "pending",
      live: 2,
      required: 3,
    });
    expect(checkSchema(0, 1).state).toBe("pending");
  });

  it("says nothing when the database could not be asked", () => {
    expect(checkSchema(null, 3).state).toBe("unknown");
    expect(checkSchema(Number.NaN, 3).state).toBe("unknown");
    expect(checkSchema(-1, 3).state).toBe("unknown");
  });
});

describe("releaseFitsDatabase", () => {
  it("offers a release whose schema is already live", () => {
    expect(releaseFitsDatabase(2, 2)).toBe(true);
    expect(releaseFitsDatabase(1, 5)).toBe(true);
  });

  it("never offers a release that needs a newer schema", () => {
    expect(releaseFitsDatabase(3, 2)).toBe(false);
  });

  it("blocks a release that needs a schema when the live one is unknown", () => {
    expect(releaseFitsDatabase(1, null)).toBe(false);
  });

  it("offers a release that needs no schema", () => {
    expect(releaseFitsDatabase(undefined, null)).toBe(true);
    expect(releaseFitsDatabase(null, null)).toBe(true);
    expect(releaseFitsDatabase(0, null)).toBe(true);
  });

  it("refuses a malformed requirement", () => {
    expect(releaseFitsDatabase(1.5, 9)).toBe(false);
    expect(releaseFitsDatabase(-1, 9)).toBe(false);
  });
});
