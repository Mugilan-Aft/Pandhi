#!/usr/bin/env node
/**
 * Runs the pgTAP tests in db/tests against a throwaway Neon branch.
 *
 *   pnpm db:test                 # every file in db/tests
 *   pnpm db:test billing_core    # only files whose name contains the text
 *   pnpm db:test logo --apply db/migrations/2026..._x.sql
 *                                # apply a new migration to the test branch
 *                                # first, before it goes to production
 *
 * 1. Creates a child branch of the linked branch, expiring in two hours in
 *    case cleanup is interrupted. (Schema-only branches are not available on
 *    projects with the Data API's anonymous role.)
 * 2. On that branch only: empties the app tables and Neon Auth users, installs
 *    pgTAP and loads db/seed/*.sql in name order.
 * 3. Runs each test file with psql (each test runs inside begin/rollback).
 * 4. Deletes the branch.
 *
 * Needs the `neon` CLI signed in (`neon login`) and linked (`neon link`), and
 * `psql` on PATH (or PSQL=/path/to/psql). No Docker, no local database.
 */
import { execFileSync, spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import { join, resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const args = process.argv.slice(2);
const applyIndex = args.indexOf("--apply");
const applyFiles =
  applyIndex >= 0
    ? args.slice(applyIndex + 1).filter((arg) => !arg.startsWith("--"))
    : [];
const filter = (applyIndex === 0 ? "" : args[0]) ?? "";
const psql = process.env.PSQL ?? "psql";
const branchName = `pgtap-${Date.now()}`;

function neon(args) {
  return execFileSync("neon", args, {
    cwd: root,
    encoding: "utf8",
    shell: process.platform === "win32",
    stdio: ["ignore", "pipe", "pipe"],
  });
}

function runPsql(url, args, env = process.env) {
  return spawnSync(psql, ["-X", "-q", "-v", "ON_ERROR_STOP=1", url, ...args], {
    encoding: "utf8",
    env,
  });
}

/** Lines of failed assertions, each followed by its TAP diagnostics. */
function failures(lines) {
  return lines.flatMap((line, index) => {
    if (!/^not ok/.test(line.trim())) {
      return [];
    }
    const notes = [];
    for (
      let next = index + 1;
      next < lines.length && /^\s*#/.test(lines[next]);
      next += 1
    ) {
      notes.push(`  ${lines[next].trim()}`);
    }
    return [[line.trim(), ...notes.slice(0, 6)].join("\n")];
  });
}

function databaseName() {
  try {
    return (
      new URL(
        process.env.DATABASE_URL_UNPOOLED ?? process.env.DATABASE_URL ?? "",
      ).pathname.slice(1) || "neondb"
    );
  } catch {
    return "neondb";
  }
}

const expiresAt = new Date(Date.now() + 2 * 60 * 60 * 1000).toISOString();
console.log(`Creating branch ${branchName} ...`);
const created = JSON.parse(
  neon([
    "branches",
    "create",
    "--name",
    branchName,
    "--expires-at",
    expiresAt,
    "--output",
    "json",
  ]),
);
let url = "";

// Never empty a database that is not the new branch.
const hostOf = (value) => {
  try {
    return new URL(value).hostname.replace("-pooler", "");
  } catch {
    return "";
  }
};

const EMPTY_BRANCH = `
do $$
begin
  execute (
    select 'truncate ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' cascade'
      from pg_tables
     where schemaname in ('public', 'app')
       -- Which migrations are applied is schema, not data: keep it.
       and (schemaname, tablename) <> ('app', 'schema_version_log')
  );
end;
$$;
delete from neon_auth.session;
delete from neon_auth.account;
delete from neon_auth.member;
delete from neon_auth.invitation;
delete from neon_auth.verification;
delete from neon_auth."user";
`;

let failed = 0;
let passed = 0;
try {
  url = neon([
    "connection-string",
    branchName,
    "--database-name",
    databaseName(),
  ]).trim();
  if (!/^postgres(ql)?:\/\//.test(url)) {
    throw new Error("Could not read the test branch connection string.");
  }
  for (const name of ["DATABASE_URL", "DATABASE_URL_UNPOOLED"]) {
    if (process.env[name] && hostOf(process.env[name]) === hostOf(url)) {
      throw new Error(
        `Refusing to run: the test branch has the same host as ${name}.`,
      );
    }
  }
  const emptied = runPsql(url, ["-1", "-c", EMPTY_BRANCH]);
  if (emptied.status !== 0) {
    throw new Error(`Emptying the test branch failed:\n${emptied.stderr}`);
  }
  const setup = runPsql(url, ["-c", "create extension if not exists pgtap"]);
  if (setup.status !== 0) {
    throw new Error(`pgTAP install failed:\n${setup.stderr}`);
  }
  for (const file of applyFiles) {
    const applied = runPsql(url, ["-1", "-f", resolve(root, file)]);
    if (applied.status !== 0) {
      throw new Error(`Applying ${file} failed:\n${applied.stderr}`);
    }
    console.log(`Applied ${file} to the test branch.`);
  }

  const seedDir = join(root, "db/seed");
  for (const file of readdirSync(seedDir)
    .filter((f) => f.endsWith(".sql"))
    .sort()) {
    const seeded = runPsql(url, ["-1", "-f", join(seedDir, file)]);
    if (seeded.status !== 0) {
      throw new Error(`Seed ${file} failed:\n${seeded.stderr}`);
    }
  }
  console.log("Seeded.");

  const testDir = join(root, "db/tests");
  const files = readdirSync(testDir)
    .filter((f) => f.endsWith(".sql") && f.includes(filter))
    .sort();
  for (const file of files) {
    // pg_session_jwt loads on first use. If that first use is inside a
    // SECURITY DEFINER helper, it drops the claims the test just set, so load
    // it up front.
    // billing_numbers.sql opens extra sessions to this branch with dblink.
    const env = {
      ...process.env,
      PGOPTIONS: `-c pgtap.dblink_conn=${url.replace(/[\\ ]/g, "\\$&")}`,
    };
    const result = runPsql(
      url,
      ["-At", "-c", "select auth.uid()", "-f", join(testDir, file)],
      env,
    );
    const output = `${result.stdout}\n${result.stderr}`;
    const lines = output.split("\n");
    const notOk = failures(lines);
    const ok = lines.filter((line) => /^ok \d+/.test(line.trim())).length;
    if (
      result.status !== 0 ||
      notOk.length > 0 ||
      /Looks like you failed/.test(output)
    ) {
      failed += 1;
      console.log(`FAIL ${file} (${ok} ok, ${notOk.length} not ok)`);
      for (const entry of notOk.slice(0, 20)) {
        console.log(entry.replace(/^/gm, "  "));
      }
      if (result.status !== 0) {
        console.log(
          result.stderr
            .trim()
            .split("\n")
            .slice(-6)
            .map((l) => `  ${l}`)
            .join("\n"),
        );
      }
    } else {
      passed += 1;
      console.log(`ok   ${file} (${ok} assertions)`);
    }
  }
} finally {
  console.log(`Deleting branch ${branchName} ...`);
  try {
    neon(["branches", "delete", created.branch?.id ?? branchName]);
  } catch (error) {
    console.error(
      `Could not delete ${branchName}; it expires at ${expiresAt}.`,
      error instanceof Error ? error.message : error,
    );
  }
}

console.log(`${passed} file(s) passed, ${failed} failed`);
process.exit(failed > 0 ? 1 : 0);
