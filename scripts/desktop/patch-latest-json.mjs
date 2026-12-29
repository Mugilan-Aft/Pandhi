#!/usr/bin/env node
/**
 * Adds requiredSchema (REQUIRED_SCHEMA of this build) and mandatory to the
 * latest.json that tauri-action wrote, after checking that it describes this
 * tag from the releases repository.
 *
 *   node scripts/desktop/patch-latest-json.mjs <latest.json> <tag> <owner/repo> <mandatory: true|false>
 */
import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import { patchManifest, requiredSchemaFrom } from "./release-lib.mjs";

const [file, tag, repo, mandatory] = process.argv.slice(2);
if (!file || !tag || !repo) {
  console.error(
    "Usage: patch-latest-json.mjs <latest.json> <tag> <owner/repo> <true|false>",
  );
  process.exit(1);
}
const root = resolve(import.meta.dirname, "../..");
const requiredSchema = requiredSchemaFrom(
  readFileSync(resolve(root, "src/lib/schema-version.ts"), "utf8"),
);
const patched = patchManifest(JSON.parse(readFileSync(file, "utf8")), {
  tag,
  repo,
  requiredSchema,
  mandatory: mandatory === "true",
});
writeFileSync(file, `${JSON.stringify(patched, null, 2)}\n`);
console.log(
  `latest.json ${tag}: requiredSchema ${requiredSchema}, mandatory ${patched.mandatory}.`,
);
