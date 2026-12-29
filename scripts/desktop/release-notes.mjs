#!/usr/bin/env node
/**
 * Reads the annotated tag's message and writes the release body and the
 * mandatory flag for the release workflow:
 *
 *   node scripts/desktop/release-notes.mjs v0.6.0 release-body.md
 *
 * Prints `mandatory=true|false` for $GITHUB_OUTPUT.
 */
import { execFileSync } from "node:child_process";
import { writeFileSync } from "node:fs";

import { manualInstallNote, parseReleaseMessage } from "./release-lib.mjs";

const [tag, out] = process.argv.slice(2);
if (!tag || !out) {
  console.error("Usage: release-notes.mjs <tag> <out-file>");
  process.exit(1);
}
const message = execFileSync(
  "git",
  ["for-each-ref", `refs/tags/${tag}`, "--format=%(contents)"],
  { encoding: "utf8" },
);
const { notes, mandatory } = parseReleaseMessage(message);
if (!notes) {
  console.error(
    `Tag ${tag} has no release notes. Use pnpm release, which writes them.`,
  );
  process.exit(1);
}
const manual = manualInstallNote(tag.slice(1));
const body = manual
  ? `${notes}\n\n**Install by hand once:** ${manual}\n`
  : `${notes}\n`;
writeFileSync(out, body);
console.log(`mandatory=${mandatory}`);
