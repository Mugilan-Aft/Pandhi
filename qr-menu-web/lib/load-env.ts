import { existsSync, readFileSync } from "node:fs";
import path from "node:path";

let loaded = false;

/**
 * Local dev keeps the Neon URL in the POS `.env`, one folder up.
 * Vercel sets DATABASE_URL on this app, so this file is never required there.
 */
export function loadSharedEnv(): void {
  if (loaded) {
    return;
  }
  loaded = true;
  const file = path.join(process.cwd(), "..", ".env");
  if (!existsSync(file)) {
    return;
  }
  const values = new Map<string, string>();
  for (const line of readFileSync(file, "utf8").split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#") || !trimmed.includes("=")) {
      continue;
    }
    const index = trimmed.indexOf("=");
    const key = trimmed.slice(0, index).trim();
    let value = trimmed.slice(index + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    values.set(key, value);
  }
  const expand = (value: string): string =>
    value.replace(/\$([A-Z0-9_]+)/g, (_, name: string) => values.get(name) ?? "");
  for (const [key, value] of values) {
    if (!process.env[key]) {
      process.env[key] = expand(value);
    }
  }
}
