import { createHash } from "node:crypto";
import {
  createWriteStream,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { pipeline } from "node:stream/promises";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

const NODE_VERSION = "22.14.0";
const TARGET = "x86_64-pc-windows-msvc";
const ARCHIVE = `node-v${NODE_VERSION}-win-x64.zip`;
const URL = `https://nodejs.org/dist/v${NODE_VERSION}/${ARCHIVE}`;

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const binaries = path.join(root, "src-tauri", "binaries");
const out = path.join(binaries, `node-${TARGET}.exe`);

mkdirSync(binaries, { recursive: true });
if (existsSync(out)) {
  console.log(`Node sidecar already present at ${out}`);
  process.exit(0);
}

const work = path.join(tmpdir(), `annamithra-node-${NODE_VERSION}`);
rmSync(work, { recursive: true, force: true });
mkdirSync(work, { recursive: true });
const zipPath = path.join(work, ARCHIVE);

console.log(`Downloading ${URL}`);
const response = await fetch(URL);
if (!response.ok || !response.body) {
  console.error(`Failed to download Node ${NODE_VERSION}: ${response.status}`);
  process.exit(1);
}
await pipeline(response.body, createWriteStream(zipPath));

const shaText = await fetch(
  `https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt`,
).then((r) => r.text());
const expected = shaText
  .split(/\r?\n/)
  .find((line) => line.endsWith(ARCHIVE))
  ?.split(/\s+/)[0];
if (!expected) {
  console.error("Could not find SHA-256 for the Node archive.");
  process.exit(1);
}
const actual = createHash("sha256").update(readFileSync(zipPath)).digest("hex");
if (actual !== expected) {
  console.error(
    `Node archive hash mismatch.\nexpected ${expected}\ngot      ${actual}`,
  );
  process.exit(1);
}

const expandDir = path.join(work, "expand");
mkdirSync(expandDir, { recursive: true });
execFileSync("powershell.exe", [
  "-NoProfile",
  "-NonInteractive",
  "-Command",
  `Expand-Archive -LiteralPath '${zipPath.replace(/'/g, "''")}' -DestinationPath '${expandDir.replace(/'/g, "''")}' -Force`,
]);

const extracted = path.join(
  expandDir,
  `node-v${NODE_VERSION}-win-x64`,
  "node.exe",
);
if (!existsSync(extracted)) {
  console.error(`Extracted node.exe not found at ${extracted}`);
  process.exit(1);
}
renameSync(extracted, out);
rmSync(work, { recursive: true, force: true });
console.log(`Prepared Node sidecar at ${out}`);
