#!/usr/bin/env node
/**
 * Writes the release build's Tauri config overlay
 * (src-tauri/tauri.release.generated.conf.json, not committed): the committed
 * src-tauri/tauri.release.conf.json plus the updater public key and endpoint
 * from the environment. Stops when one is missing.
 *
 *   TAURI_UPDATER_PUBKEY=… RELEASES_REPO=owner/name node scripts/desktop/release-config.mjs
 *
 * Optional UPDATER_ENDPOINT replaces the releases repo's latest.json URL.
 * Also refuses to run when a server secret is in the environment: a release
 * build must not see one (docs/desktop-updates.md).
 */
import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import {
  FORBIDDEN_BUILD_VARS,
  missingVars,
  REQUIRED_PUBLIC_VARS,
  releaseConfig,
} from "./release-lib.mjs";

const root = resolve(import.meta.dirname, "../..");
const problems = [];

const present = FORBIDDEN_BUILD_VARS.filter((name) =>
  process.env[name]?.trim(),
);
if (present.length > 0) {
  problems.push(
    `Server secrets must not be set for a release build: ${present.join(", ")}.`,
  );
}
for (const name of missingVars(process.env, REQUIRED_PUBLIC_VARS)) {
  problems.push(`${name} is not set (repository variable).`);
}

const template = JSON.parse(
  readFileSync(resolve(root, "src-tauri/tauri.release.conf.json"), "utf8"),
);
const { config, problems: configProblems } = releaseConfig(
  template,
  process.env,
);
problems.push(...configProblems);

if (problems.length > 0) {
  console.error(`Release config not written:\n- ${problems.join("\n- ")}`);
  process.exit(1);
}

const target = resolve(root, "src-tauri/tauri.release.generated.conf.json");
writeFileSync(target, `${JSON.stringify(config, null, 2)}\n`);
console.log(
  `Wrote ${target} (endpoint ${config.plugins.updater.endpoints[0]}).`,
);
