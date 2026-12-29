import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";

import { expect, it } from "vitest";

const hex = /#[0-9A-Fa-f]{3,8}\b/;

function isThemeLayer(path: string): boolean {
  return path.startsWith("src/themes/");
}

function filesUnder(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) {
      return filesUnder(path);
    }
    return path;
  });
}

it("keeps hex colours inside the theme layer", () => {
  const root = join(import.meta.dirname, "../..");
  const offenders = filesUnder(join(root, "src"))
    .filter((path) => /\.(ts|tsx|css)$/.test(path))
    .map((path) => relative(root, path).replaceAll("\\", "/"))
    .filter((path) => !isThemeLayer(path))
    .filter((path) => hex.test(readFileSync(join(root, path), "utf8")));

  expect(offenders).toEqual([]);
});
