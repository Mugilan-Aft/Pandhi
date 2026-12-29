import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const { assertReadyToServe, parseServerEnv, serverEnvSchema } =
  await import("@/lib/env.server");

const validServer = {
  NEXT_PUBLIC_NEON_DATA_API_URL:
    "https://ep-example.apirest.region.aws.neon.tech/neondb/rest/v1",
  NEXT_PUBLIC_NEON_REALTIME_URL:
    "wss://ep-example.realtime.region.aws.neon.tech",
  NEXT_PUBLIC_NEON_STORAGE_URL:
    "https://ep-example.storage.region.aws.neon.tech",
  DATABASE_URL:
    "postgresql://app:secret@ep-example-pooler.region.aws.neon.tech/neondb?sslmode=require",
  NEON_AUTH_BASE_URL:
    "https://ep-example.neonauth.region.aws.neon.tech/neondb/auth",
  NEON_AUTH_COOKIE_SECRET: "x".repeat(32),
  NEON_REALTIME_SECRET: "realtime-secret",
  AWS_ACCESS_KEY_ID: "access-key",
  AWS_SECRET_ACCESS_KEY: "secret-key",
  AWS_ENDPOINT_URL_S3: "https://ep-example.storage.region.aws.neon.tech",
  AWS_REGION: "ap-southeast-1",
};

describe("parseServerEnv", () => {
  it("returns the server and public variables", () => {
    expect(parseServerEnv(validServer)).toEqual(validServer);
  });

  it("throws when a server secret is missing", () => {
    const { DATABASE_URL: _omitted, ...rest } = validServer;
    expect(() => parseServerEnv(rest)).toThrow(/DATABASE_URL/);
  });

  it("requires a cookie secret of 32 or more characters", () => {
    expect(() =>
      parseServerEnv({ ...validServer, NEON_AUTH_COOKIE_SECRET: "short" }),
    ).toThrow(/NEON_AUTH_COOKIE_SECRET/);
  });
});

describe("assertReadyToServe", () => {
  const placeholders = parseServerEnv({
    ...validServer,
    NEON_REALTIME_SECRET: "replace_me",
    AWS_SECRET_ACCESS_KEY: "replace_me",
  });

  it("allows placeholders while developing and during the production build", () => {
    expect(() =>
      assertReadyToServe(placeholders, "development", undefined),
    ).not.toThrow();
    expect(() =>
      assertReadyToServe(placeholders, "production", "phase-production-build"),
    ).not.toThrow();
  });

  it("refuses placeholders when the production server starts", () => {
    expect(() =>
      assertReadyToServe(placeholders, "production", "phase-production-server"),
    ).toThrow(/placeholder environment values/);
  });
});

describe("server secret boundary", () => {
  const root = resolve(import.meta.dirname, "../..");
  const secrets = [
    "DATABASE_URL",
    "NEON_AUTH_COOKIE_SECRET",
    "NEON_AUTH_ADMIN_PASSWORD",
    "NEON_REALTIME_SECRET",
    "AWS_SECRET_ACCESS_KEY",
  ];

  it("imports server-only in every module that reads a server secret", () => {
    for (const [relativePath, secret] of [
      ["src/lib/env.server.ts", "NEON_AUTH_COOKIE_SECRET"],
      ["src/lib/db/pool.ts", "DATABASE_URL"],
      ["src/lib/auth/neon.ts", "NEON_AUTH_COOKIE_SECRET"],
      ["src/lib/auth/admin.ts", "NEON_AUTH_ADMIN_PASSWORD"],
      ["src/lib/live/server.ts", "NEON_REALTIME_SECRET"],
    ]) {
      const source = readFileSync(resolve(root, relativePath), "utf8");
      expect(source).toContain('import "server-only"');
      expect(source).toContain(secret);
    }
  });

  it("keeps server secrets out of browser modules", () => {
    for (const relativePath of [
      "src/lib/env.ts",
      "src/lib/db/client.ts",
      "src/lib/live/client.ts",
      "src/lib/auth/data-token.ts",
      "src/app/providers.tsx",
      "src/app/layout.tsx",
      "src/app/api/health/route.ts",
    ]) {
      const source = readFileSync(resolve(root, relativePath), "utf8");
      for (const secret of secrets) {
        expect(source).not.toContain(secret);
      }
    }
  });
});

describe("desktop settings check", () => {
  it("requires the same keys as the server schema", () => {
    // The Tauri shell validates the till's .env before starting the server;
    // its list must match what src/instrumentation.ts parses at boot.
    const rust = readFileSync(
      resolve(import.meta.dirname, "../../src-tauri/src/env_config.rs"),
      "utf8",
    );
    const block = /REQUIRED_KEYS: &\[&str\] = &\[([^\]]*)\]/.exec(rust)?.[1];
    const rustKeys = [...(block ?? "").matchAll(/"([A-Z0-9_]+)"/g)].map(
      (match) => match[1],
    );

    expect(rustKeys.sort()).toEqual(Object.keys(serverEnvSchema.shape).sort());
  });
});
