/**
 * Full custom-format dump of the Neon DB used by the till (.env DATABASE_URL_UNPOOLED).
 * Requires pg_dump on PATH (PostgreSQL client tools).
 */
import { spawnSync } from "node:child_process";
import { mkdirSync, statSync } from "node:fs";
import path from "node:path";

const url = process.env.DATABASE_URL_UNPOOLED || process.env.DATABASE_URL;
if (!url) {
  console.error("DATABASE_URL_UNPOOLED / DATABASE_URL missing");
  process.exit(1);
}

const stamp = new Date().toISOString().slice(0, 10);
const dir = path.join(process.cwd(), "backups");
mkdirSync(dir, { recursive: true });
const file = path.join(dir, `neon-before-cleanup-${stamp}.dump`);

const dump = spawnSync(
  "pg_dump",
  ["--format=custom", "--file", file, "--dbname", url],
  { encoding: "utf8", windowsHide: true },
);
if (dump.status !== 0) {
  console.error(dump.stderr || dump.stdout || "pg_dump failed");
  console.error(
    "Install PostgreSQL client tools so pg_dump is on PATH, then re-run.",
  );
  process.exit(dump.status ?? 1);
}

const size = statSync(file).size;
if (size < 1024) {
  console.error(`Backup too small (${size} bytes): ${file}`);
  process.exit(1);
}

const list = spawnSync("pg_restore", ["--list", file], {
  encoding: "utf8",
  windowsHide: true,
});
if (list.status !== 0) {
  console.error(list.stderr || "pg_restore --list failed");
  process.exit(list.status ?? 1);
}

const entries = (list.stdout || "").split(/\r?\n/).filter(Boolean).length;
console.log(JSON.stringify({ file, bytes: size, listEntries: entries }, null, 2));
