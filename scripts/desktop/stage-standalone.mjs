/**
 * Stage the Next standalone server for the Tauri bundle.
 *
 * pnpm's standalone output is a tree of symlinks into node_modules/.pnpm, and
 * packages find their dependencies through the symlink's real path. The NSIS
 * installer copies symlinks as plain folders, so an installed `pg` could no
 * longer see its sibling `pg-types` and every database call failed.
 *
 * This script writes a symlink-free, npm-style hoisted node_modules instead:
 * one copy of each package at the top, plus a nested copy only where a package
 * needs a different version than the hoisted one. The staged tree then works
 * exactly the same after any copy, with no first-launch fix-ups.
 */
import {
  cpSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
} from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../..",
);
const standalone = path.join(root, ".next", "standalone");
const staticDir = path.join(root, ".next", "static");
const publicDir = path.join(root, "public");
const assetsDir = path.join(root, "assets");
const outDir = path.join(root, "src-tauri", "resources", "server");

if (!existsSync(path.join(standalone, "server.js"))) {
  console.error(
    "Missing .next/standalone/server.js. Run DESKTOP_BUILD=1 pnpm build first.",
  );
  process.exit(1);
}

const srcNodeModules = path.join(standalone, "node_modules");
const srcNextNodeModules = path.join(standalone, ".next", "node_modules");
const pnpmStore = path.join(srcNodeModules, ".pnpm");

// The only things that ship from the standalone root. Next also copies .env
// files there, and any project file whose path looks like one the server
// builds at run time (sources, docs, src-tauri/target). node_modules, static
// files, public and assets are placed below.
const SHIP_AT_ROOT = new Set([".next", "package.json", "server.js"]);

rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });

cpSync(standalone, outDir, {
  recursive: true,
  filter: (src) => {
    const rel = path.relative(standalone, src);
    if (rel === "") return true;
    if (!SHIP_AT_ROOT.has(rel.split(path.sep)[0])) return false;
    if (rel === path.join(".next", "node_modules")) return false;
    return true;
  },
});

/** Package names in a node_modules dir, with @scope/name expanded. */
function packageNames(dir) {
  if (!existsSync(dir)) return [];
  const names = [];
  for (const entry of readdirSync(dir)) {
    if (entry.startsWith(".")) continue;
    if (entry.startsWith("@")) {
      for (const sub of readdirSync(path.join(dir, entry))) {
        names.push(`${entry}/${sub}`);
      }
    } else {
      names.push(entry);
    }
  }
  return names;
}

/** pnpm package real path -> { name: real path } of its dependencies. */
const depsCache = new Map();
function depsOf(realPkg) {
  if (depsCache.has(realPkg)) return depsCache.get(realPkg);
  const deps = new Map();
  // .pnpm/<id>/node_modules/<name or @scope/name>
  const rel = path.relative(pnpmStore, realPkg);
  if (!rel.startsWith("..")) {
    const parts = rel.split(path.sep);
    const nm = path.join(pnpmStore, parts[0], parts[1]);
    const own = parts.slice(2).join("/");
    for (const name of packageNames(nm)) {
      if (name === own) continue;
      const full = path.join(nm, ...name.split("/"));
      try {
        deps.set(name, realpathSync(full));
      } catch {
        // dangling optional dependency: skip
      }
    }
  }
  depsCache.set(realPkg, deps);
  return deps;
}

/** dest dir -> real source path, for every package we place. */
const placed = new Map();
const queue = [];

function place(dest, realPkg) {
  if (placed.has(dest)) return;
  placed.set(dest, realPkg);
  cpSync(realPkg, dest, { recursive: true, dereference: true });
  queue.push(dest);
}

/** What Node would load for `name` when required from inside `fromDir`. */
function resolveFrom(fromDir, name) {
  let dir = fromDir;
  for (;;) {
    const candidate = path.join(dir, "node_modules", ...name.split("/"));
    if (placed.has(candidate)) return placed.get(candidate);
    if (dir === outDir) return null;
    const parent = path.dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}

// 1. Choose the hoisted (top-level) version of every package: the app's
//    direct dependencies first, then pnpm's own hoist, then anything else.
const hoisted = new Map();
const hoist = (name, full) => {
  if (hoisted.has(name)) return;
  try {
    hoisted.set(name, realpathSync(full));
  } catch {
    // dangling link: skip
  }
};
for (const name of packageNames(srcNodeModules)) {
  hoist(name, path.join(srcNodeModules, ...name.split("/")));
}
const pnpmHoist = path.join(pnpmStore, "node_modules");
for (const name of packageNames(pnpmHoist)) {
  hoist(name, path.join(pnpmHoist, ...name.split("/")));
}
if (existsSync(pnpmStore)) {
  for (const id of readdirSync(pnpmStore)) {
    if (id === "node_modules" || id.startsWith(".")) continue;
    const nm = path.join(pnpmStore, id, "node_modules");
    for (const name of packageNames(nm)) {
      const full = path.join(nm, ...name.split("/"));
      if (!lstatSync(full).isSymbolicLink()) hoist(name, full);
    }
  }
}

const outNodeModules = path.join(outDir, "node_modules");
for (const [name, realPkg] of hoisted) {
  place(path.join(outNodeModules, ...name.split("/")), realPkg);
}

// 2. Next's traced externals (.next/node_modules/pg-<hash> and friends).
const outNextNodeModules = path.join(outDir, ".next", "node_modules");
for (const name of packageNames(srcNextNodeModules)) {
  const full = path.join(srcNextNodeModules, ...name.split("/"));
  place(path.join(outNextNodeModules, ...name.split("/")), realpathSync(full));
}

// 3. Nest a copy wherever a package would otherwise load the wrong version.
let nested = 0;
while (queue.length > 0) {
  const dest = queue.shift();
  if (dest.split(`${path.sep}node_modules${path.sep}`).length > 24) {
    throw new Error(`Dependency nesting too deep at ${dest}`);
  }
  for (const [name, realDep] of depsOf(placed.get(dest))) {
    if (resolveFrom(dest, name) === realDep) continue;
    place(path.join(dest, "node_modules", ...name.split("/")), realDep);
    nested += 1;
  }
}

mkdirSync(path.join(outDir, ".next"), { recursive: true });
cpSync(staticDir, path.join(outDir, ".next", "static"), { recursive: true });
if (existsSync(publicDir)) {
  cpSync(publicDir, path.join(outDir, "public"), { recursive: true });
}
if (existsSync(assetsDir)) {
  cpSync(assetsDir, path.join(outDir, "assets"), { recursive: true });
}

// 4. Verify: no symlink may reach the installer, and every dependency of
//    every placed package must resolve to the exact copy pnpm linked.
const links = [];
(function walk(dir) {
  for (const entry of readdirSync(dir)) {
    const full = path.join(dir, entry);
    const st = lstatSync(full);
    if (st.isSymbolicLink()) links.push(full);
    else if (st.isDirectory()) walk(full);
  }
})(outDir);
if (links.length > 0) {
  console.error(`Staged server still has symlinks:\n${links.join("\n")}`);
  process.exit(1);
}

const versionOf = (dir) =>
  JSON.parse(readFileSync(path.join(dir, "package.json"), "utf8")).version;
const broken = [];
for (const [dest, realPkg] of placed) {
  for (const [name, realDep] of depsOf(realPkg)) {
    const got = resolveFrom(dest, name);
    if (got !== realDep) {
      broken.push(`${path.relative(outDir, dest)} -> ${name}`);
    }
  }
  if (!existsSync(path.join(dest, "package.json"))) continue;
  if (versionOf(dest) !== versionOf(realPkg)) {
    broken.push(`${path.relative(outDir, dest)} version mismatch`);
  }
}
if (broken.length > 0) {
  console.error(
    `Unresolved dependencies in staged server:\n${broken.join("\n")}`,
  );
  process.exit(1);
}

console.log(`Staged Next standalone server at ${outDir}`);
console.log(`Placed ${placed.size} packages (${nested} nested), no symlinks.`);
