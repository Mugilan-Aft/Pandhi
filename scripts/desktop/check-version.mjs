#!/usr/bin/env node
/**
 * Fails unless the tag (vX.Y.Z) equals the version in package.json,
 * src-tauri/Cargo.toml and src-tauri/tauri.conf.json.
 *
 *   node scripts/desktop/check-version.mjs v0.6.0
 */
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { cargoVersion, versionProblems } from "./release-lib.mjs";

const root = resolve(import.meta.dirname, "../..");
const tag = process.argv[2] ?? process.env.GITHUB_REF_NAME ?? "";

const read = (file) => readFileSync(resolve(root, file), "utf8");
const problems = versionProblems(tag, {
  packageJson: JSON.parse(read("package.json")).version ?? null,
  cargoToml: cargoVersion(read("src-tauri/Cargo.toml")),
  tauriConf: JSON.parse(read("src-tauri/tauri.conf.json")).version ?? null,
});

if (problems.length > 0) {
  console.error(`Version check failed:\n- ${problems.join("\n- ")}`);
  process.exit(1);
}
console.log(`${tag}: package.json, Cargo.toml and tauri.conf.json agree.`);
