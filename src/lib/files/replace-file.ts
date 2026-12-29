import { randomBytes } from "node:crypto";
import { mkdir, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";

/**
 * Replaces a file whole, so a stop part-way never leaves half of it. Windows
 * refuses the swap for a moment while antivirus or another write has the old
 * file open, so it waits briefly and tries again.
 */

const BUSY = new Set(["EPERM", "EACCES", "EBUSY"]);
const WAITS_MS = [20, 50, 100, 200, 400, 800];

/** One write at a time per file, in order. */
const tails = new Map<string, Promise<unknown>>();

export type SwapFile = (from: string, to: string) => Promise<void>;

export function replaceFile(
  file: string,
  contents: string | Uint8Array,
  swap: SwapFile = rename,
): Promise<void> {
  const write = async () => {
    await mkdir(path.dirname(file), { recursive: true });
    const temp = `${file}.${randomBytes(4).toString("hex")}.tmp`;
    await writeFile(temp, contents);
    for (let attempt = 0; ; attempt += 1) {
      try {
        await swap(temp, file);
        return;
      } catch (error) {
        const wait = WAITS_MS[attempt];
        const code = (error as NodeJS.ErrnoException).code ?? "";
        if (wait === undefined || !BUSY.has(code)) {
          await rm(temp, { force: true }).catch(() => {});
          throw error;
        }
        await new Promise((resolve) => setTimeout(resolve, wait));
      }
    }
  };
  const next = (tails.get(file) ?? Promise.resolve()).then(write, write);
  const settled = next.catch(() => {});
  tails.set(file, settled);
  void settled.then(() => {
    if (tails.get(file) === settled) {
      tails.delete(file);
    }
  });
  return next;
}
