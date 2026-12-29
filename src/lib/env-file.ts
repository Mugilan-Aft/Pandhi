import type { EnvSource } from "./env";

/**
 * Fill keys that are still unset. Existing environment values win. A value
 * that is just `$NAME` points at another variable, as Next.js expands in
 * .env files: it takes that variable's value (or its example).
 */
export function fillUnsetEnv(target: EnvSource, example: string): void {
  const entries: [string, string][] = [];
  for (const line of example.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) {
      continue;
    }

    const separator = trimmed.indexOf("=");
    if (separator === -1) {
      continue;
    }

    entries.push([
      trimmed.slice(0, separator).trim(),
      trimmed.slice(separator + 1).trim(),
    ]);
  }

  const examples = new Map(entries);
  for (const [key, value] of entries) {
    if (target[key]) {
      continue;
    }
    const reference = /^\$([A-Z0-9_]+)$/.exec(value)?.[1];
    target[key] = reference
      ? (target[reference] ?? examples.get(reference) ?? value)
      : value;
  }
}
