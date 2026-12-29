import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

/**
 * End-to-end tests settle, void and edit data, so they run only against a
 * Neon test branch described in `.env.e2e` (never committed). See
 * docs/neon-migration.md, "End-to-end tests". Specs skip when it is missing.
 */
const REQUIRED = [
  "DATABASE_URL",
  "NEON_AUTH_BASE_URL",
  "NEXT_PUBLIC_NEON_DATA_API_URL",
  "E2E_STAFF_PASSWORD",
] as const;

export type E2eEnv = Record<(typeof REQUIRED)[number], string> &
  Record<string, string>;

export function parseEnvFile(path: string): Record<string, string> {
  if (!existsSync(path)) {
    return {};
  }
  const result: Record<string, string> = {};
  for (const line of readFileSync(path, "utf8").split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) {
      continue;
    }
    const idx = trimmed.indexOf("=");
    if (idx <= 0) {
      continue;
    }
    result[trimmed.slice(0, idx)] = trimmed
      .slice(idx + 1)
      .replace(/^(["'])(.*)\1$/, "$2");
  }
  return result;
}

function hostOf(url: string | undefined): string {
  try {
    return new URL(url ?? "").hostname.replace("-pooler", "");
  } catch {
    return "";
  }
}

export function e2eEnv(): E2eEnv | undefined {
  const root = process.cwd();
  const values = parseEnvFile(resolve(root, ".env.e2e"));
  if (!REQUIRED.every((key) => values[key])) {
    return undefined;
  }
  const appEnv = parseEnvFile(resolve(root, ".env"));
  const testHost = hostOf(values.DATABASE_URL);
  if (
    testHost === hostOf(appEnv.DATABASE_URL) ||
    testHost === hostOf(appEnv.DATABASE_URL_UNPOOLED)
  ) {
    throw new Error(
      ".env.e2e points at the same database as .env. End-to-end tests change data; use a Neon test branch.",
    );
  }
  return values as E2eEnv;
}

export const NO_TEST_BRANCH = "no Neon test branch configured (.env.e2e)";
