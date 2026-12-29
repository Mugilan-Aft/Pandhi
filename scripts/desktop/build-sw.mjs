/**
 * Write the service worker into the staged desktop server as static files.
 *
 * `src/app/serwist/[path]/route.ts` bundles `src/sw.ts` with esbuild on the
 * first request. That works with the dev tree, but the installed till has
 * neither esbuild nor the source, so /serwist/sw.js failed there. This runs
 * the same route once at package time and saves its output under
 * public/serwist/, which Next serves ahead of the dynamic route.
 *
 * Run after `pnpm build` (the precache list comes from .next) and after
 * stage-standalone.mjs. Needs Node with TypeScript type stripping.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../..",
);
const outDir = path.join(
  root,
  "src-tauri",
  "resources",
  "server",
  "public",
  "serwist",
);

process.chdir(root);
const route = await import(
  pathToFileURL(path.join(root, "src", "app", "serwist", "[path]", "route.ts"))
    .href
);

const params = await route.generateStaticParams();
if (!params.some(({ path: file }) => file === "sw.js")) {
  console.error("The serwist route did not produce sw.js.");
  process.exit(1);
}

mkdirSync(outDir, { recursive: true });
for (const { path: file } of params) {
  const response = await route.GET(new Request("http://127.0.0.1/"), {
    params: Promise.resolve({ path: file }),
  });
  const body = await response.text();
  if (!response.ok || body.length === 0) {
    console.error(`Service worker file ${file} came back empty.`);
    process.exit(1);
  }
  writeFileSync(path.join(outDir, file), body, "utf8");
  console.log(`Wrote public/serwist/${file} (${body.length} bytes)`);
}
