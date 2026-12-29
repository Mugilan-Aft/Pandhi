#!/usr/bin/env node
/**
 * Cuts a desktop release (docs/desktop-updates.md, Release steps).
 *
 *   pnpm release patch --notes "What changed, for staff."
 *   pnpm release minor --notes-file docs/release-notes/0.6.0.md
 *   pnpm release patch --mandatory --notes "…"
 *
 * Refuses on a dirty tree, off main, behind origin/main, or when a check
 * fails (lint, typecheck, unit tests, the shell's Rust tests). Then bumps
 * package.json, src-tauri/Cargo.toml (+ Cargo.lock) and
 * src-tauri/tauri.conf.json, commits "desktop: version X.Y.Z", creates the
 * annotated tag vX.Y.Z (the notes are its message) and pushes the commit and
 * the tag to main. The tag starts the release workflow, which builds a DRAFT.
 */
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import {
  bumpVersion,
  cargoVersion,
  releaseMessage,
  setCargoLockVersion,
  setCargoVersion,
  versionProblems,
} from "./desktop/release-lib.mjs";

const root = resolve(import.meta.dirname, "..");
const args = process.argv.slice(2);
const kind = args[0];

function fail(message) {
  console.error(`release: ${message}`);
  process.exit(1);
}

function option(name) {
  const index = args.indexOf(name);
  return index >= 0 ? args[index + 1] : undefined;
}

function run(command, commandArgs, { cwd = root, quiet = false } = {}) {
  const result = spawnSync(command, commandArgs, {
    cwd,
    encoding: "utf8",
    shell: process.platform === "win32",
    stdio: quiet ? ["ignore", "pipe", "pipe"] : "inherit",
  });
  return { ok: result.status === 0, out: (result.stdout ?? "").trim() };
}

function git(...gitArgs) {
  const result = run("git", gitArgs, { quiet: true });
  if (!result.ok) {
    fail(`git ${gitArgs.join(" ")} failed.`);
  }
  return result.out;
}

if (!["patch", "minor", "major"].includes(kind ?? "")) {
  fail(
    'usage: pnpm release patch|minor|major --notes "…" | --notes-file <file> [--mandatory]',
  );
}
const notesFile = option("--notes-file");
const notes = notesFile
  ? readFileSync(resolve(root, notesFile), "utf8")
  : (option("--notes") ?? "");
const message = (() => {
  try {
    return releaseMessage(notes, args.includes("--mandatory"));
  } catch (error) {
    return fail(error.message);
  }
})();

// 1. A clean main that matches origin.
if (git("status", "--porcelain") !== "") {
  fail(
    "the working tree is not clean. Commit or remove every change first (git status).",
  );
}
if (git("rev-parse", "--abbrev-ref", "HEAD") !== "main") {
  fail("releases are cut from main only.");
}
git("fetch", "origin", "main", "--tags");
if (git("rev-parse", "HEAD") !== git("rev-parse", "origin/main")) {
  fail("main is not the same as origin/main. Pull or push first.");
}

// 2. The checks.
for (const [label, command, commandArgs, cwd] of [
  ["lint", "pnpm", ["lint"], root],
  ["typecheck", "pnpm", ["typecheck"], root],
  ["unit tests", "pnpm", ["test"], root],
  ["shell tests", "cargo", ["test", "--quiet"], resolve(root, "src-tauri")],
]) {
  console.log(`release: ${label}…`);
  if (!run(command, commandArgs, { cwd }).ok) {
    fail(`${label} failed. Nothing was changed.`);
  }
}

// 3. Bump the three versions.
const paths = {
  packageJson: resolve(root, "package.json"),
  cargoToml: resolve(root, "src-tauri/Cargo.toml"),
  cargoLock: resolve(root, "src-tauri/Cargo.lock"),
  tauriConf: resolve(root, "src-tauri/tauri.conf.json"),
};
const packageJson = JSON.parse(readFileSync(paths.packageJson, "utf8"));
const current = packageJson.version;
const next = bumpVersion(current, kind);
const tag = `v${next}`;
if (git("tag", "--list", tag) !== "") {
  fail(`tag ${tag} already exists.`);
}

const replaceVersion = (text, from, to) =>
  text.replace(`"version": "${from}"`, `"version": "${to}"`);
writeFileSync(
  paths.packageJson,
  replaceVersion(readFileSync(paths.packageJson, "utf8"), current, next),
);
writeFileSync(
  paths.tauriConf,
  replaceVersion(readFileSync(paths.tauriConf, "utf8"), current, next),
);
const cargoToml = setCargoVersion(readFileSync(paths.cargoToml, "utf8"), next);
writeFileSync(paths.cargoToml, cargoToml);
writeFileSync(
  paths.cargoLock,
  setCargoLockVersion(
    readFileSync(paths.cargoLock, "utf8"),
    "annamithra-pos",
    next,
  ),
);

const problems = versionProblems(tag, {
  packageJson: JSON.parse(readFileSync(paths.packageJson, "utf8")).version,
  cargoToml: cargoVersion(cargoToml),
  tauriConf: JSON.parse(readFileSync(paths.tauriConf, "utf8")).version,
});
if (problems.length > 0) {
  git("checkout", "--", "package.json", "src-tauri");
  fail(`the bump went wrong, reverted:\n- ${problems.join("\n- ")}`);
}

// 4. Commit, tag, push.
git(
  "add",
  "package.json",
  "src-tauri/Cargo.toml",
  "src-tauri/Cargo.lock",
  "src-tauri/tauri.conf.json",
);
git("commit", "-m", `desktop: version ${next}`);
const tagged = spawnSync("git", ["tag", "-a", tag, "-F", "-"], {
  cwd: root,
  input: message,
  encoding: "utf8",
});
if (tagged.status !== 0) {
  fail(
    `could not create ${tag}. The version commit is local; remove it with git reset --hard HEAD~1.`,
  );
}
if (!run("git", ["push", "--atomic", "origin", "main", tag]).ok) {
  fail(
    `push failed. The commit and ${tag} are local; push them with: git push --atomic origin main ${tag}`,
  );
}
console.log(
  `release: ${current} -> ${next}. Pushed main and ${tag}; the release workflow builds a draft.`,
);
