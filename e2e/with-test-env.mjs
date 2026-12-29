// Runs a command (the e2e build or server) with the Neon test branch settings
// from .env.e2e layered over the current environment. NEXT_PUBLIC_* values are
// inlined at build time, so the build must run through this too.
import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

const path = resolve(process.cwd(), ".env.e2e");
const env = { ...process.env };
if (existsSync(path)) {
  for (const line of readFileSync(path, "utf8").split(/\r?\n/)) {
    const trimmed = line.trim();
    const idx = trimmed.indexOf("=");
    if (!trimmed || trimmed.startsWith("#") || idx <= 0) {
      continue;
    }
    env[trimmed.slice(0, idx)] = trimmed
      .slice(idx + 1)
      .replace(/^(["'])(.*)\1$/, "$2");
  }
} else {
  console.warn("No .env.e2e; the e2e specs will be skipped.");
}

const child = spawn(process.argv[2], process.argv.slice(3), {
  env,
  stdio: "inherit",
  shell: true,
});
child.on("exit", (code) => {
  process.exit(code ?? 1);
});
