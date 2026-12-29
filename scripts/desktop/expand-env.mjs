/**
 * Expand Next-style `$OTHER_VAR` aliases in a dotenv file.
 * Usage: node scripts/desktop/expand-env.mjs <src.env> <dest.env>
 */
import { readFileSync, writeFileSync } from "node:fs";

const [, , src, dest] = process.argv;
if (!src || !dest) {
  console.error("Usage: node scripts/desktop/expand-env.mjs <src.env> <dest.env>");
  process.exit(1);
}

const map = new Map();
for (const line of readFileSync(src, "utf8").split(/\r?\n/)) {
  const trimmed = line.trim();
  if (!trimmed || trimmed.startsWith("#") || !trimmed.includes("=")) continue;
  const i = trimmed.indexOf("=");
  let key = trimmed.slice(0, i).trim();
  let value = trimmed.slice(i + 1).trim();
  if (
    (value.startsWith('"') && value.endsWith('"')) ||
    (value.startsWith("'") && value.endsWith("'"))
  ) {
    value = value.slice(1, -1);
  }
  map.set(key, value);
}

for (const [key, value] of [...map.entries()]) {
  const match = /^\$([A-Z0-9_]+)$/.exec(value);
  if (match && map.has(match[1])) {
    map.set(key, map.get(match[1]));
  }
}

writeFileSync(
  dest,
  [...map.entries()].map(([k, v]) => `${k}=${v}`).join("\n") + "\n",
  "utf8",
);

for (const key of [
  "NEXT_PUBLIC_NEON_DATA_API_URL",
  "NEXT_PUBLIC_NEON_REALTIME_URL",
  "NEXT_PUBLIC_NEON_STORAGE_URL",
]) {
  const value = map.get(key) || "";
  const kind =
    value.startsWith("http") || value.startsWith("wss") ? "url" : "other";
  console.log(`${key} kind=${kind} len=${value.length}`);
}
