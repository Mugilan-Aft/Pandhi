import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../..",
);

function run(command, args, env = {}) {
  const result = spawnSync(command, args, {
    cwd: root,
    env: { ...process.env, ...env },
    stdio: "inherit",
    shell: process.platform === "win32",
  });
  if (result.status !== 0) {
    process.exit(result.status ?? 1);
  }
}

console.log("Building Next.js standalone for the desktop shell…");
run("pnpm", ["run", "build"], { DESKTOP_BUILD: "1" });
run("node", ["scripts/desktop/stage-standalone.mjs"]);
run(
  "node",
  [
    "--experimental-strip-types",
    "--no-warnings",
    "scripts/desktop/build-sw.mjs",
  ],
  {
    NODE_ENV: "production",
  },
);
run("node", ["scripts/desktop/prepare-node.mjs"]);
console.log("Desktop prepare finished.");
