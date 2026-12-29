#!/usr/bin/env node
/**
 * One-time: create the staff login accounts in Neon Auth.
 *
 * Usage:
 *   node --env-file=.env scripts/create-staff-logins.mjs <passwords.json> [out.json]
 *
 * <passwords.json> is a file you keep OUTSIDE the repo:
 *   [{ "email": "owner@example.com", "name": "Owner", "password": "..." }, ...]
 *
 * Each account is created through Neon Auth's email sign-up endpoint, so the
 * password is hashed by Neon Auth; this script never stores it. Sign-up must
 * be enabled while it runs; turn it off afterwards:
 *   neon neon-auth config email-password update --disable-sign-up true
 *
 * Prints (and writes to [out.json]) the email -> new user id map, which the
 * data restore uses to re-link staff rows to their new login.
 */
import { readFileSync, writeFileSync } from "node:fs";

const [passwordsPath, outPath] = process.argv.slice(2);
const baseUrl = process.env.NEON_AUTH_BASE_URL?.replace(/\/$/, "");
if (!passwordsPath || !baseUrl) {
  console.error(
    "Usage: node --env-file=.env scripts/create-staff-logins.mjs <passwords.json> [out.json] (needs NEON_AUTH_BASE_URL)",
  );
  process.exit(1);
}

const accounts = JSON.parse(readFileSync(passwordsPath, "utf8"));
// Neon Auth allows localhost origins by default; production origins must be
// added with `neon neon-auth domain add`.
const origin = process.env.APP_ORIGIN ?? "http://localhost:3000";
const created = [];
let failed = 0;

for (const account of accounts) {
  if (!account.email || !account.password || account.password.length < 12) {
    console.error(
      `skip ${account.email ?? "(no email)"}: password must be 12+ characters`,
    );
    failed += 1;
    continue;
  }
  const response = await fetch(`${baseUrl}/sign-up/email`, {
    method: "POST",
    headers: { "content-type": "application/json", origin },
    body: JSON.stringify({
      email: account.email,
      password: account.password,
      name: account.name ?? account.email.split("@")[0],
    }),
  });
  const body = await response.json().catch(() => ({}));
  const id = body?.user?.id;
  if (!response.ok || typeof id !== "string") {
    console.error(
      `fail ${account.email}: ${response.status} ${body?.message ?? body?.code ?? ""}`,
    );
    failed += 1;
    continue;
  }
  created.push({ email: account.email, id });
  console.log(`ok   ${account.email}`);
}

if (outPath) {
  writeFileSync(outPath, JSON.stringify(created, null, 2));
}
console.log(`${created.length} created, ${failed} failed`);
process.exit(failed > 0 ? 1 : 0);
