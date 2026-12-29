import { mkdtemp, readFile, readdir, rename, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { replaceFile, type SwapFile } from "@/lib/files/replace-file";

let dir: string;
beforeEach(async () => {
  dir = await mkdtemp(path.join(tmpdir(), "pos-replace-"));
});
afterEach(() => rm(dir, { recursive: true, force: true }));

const refused = (code: string) => Object.assign(new Error(code), { code });

describe("replaceFile", () => {
  it("keeps the last of many writes at once, whole, with no leftovers", async () => {
    const file = path.join(dir, "a", "data.json");
    await Promise.all(
      Array.from({ length: 25 }, (_, index) =>
        replaceFile(file, `${index}`.repeat(2000)),
      ),
    );
    expect(await readFile(file, "utf8")).toBe("24".repeat(2000));
    expect(await readdir(path.dirname(file))).toEqual(["data.json"]);
  });

  it("tries again while Windows holds the file", async () => {
    const file = path.join(dir, "busy");
    const swap = vi
      .fn<SwapFile>(rename)
      .mockRejectedValueOnce(refused("EPERM"))
      .mockRejectedValueOnce(refused("EBUSY"));
    await replaceFile(file, "ok", swap);
    expect(swap).toHaveBeenCalledTimes(3);
    expect(await readFile(file, "utf8")).toBe("ok");
  });

  it("reports other failures at once, and the next write still works", async () => {
    const file = path.join(dir, "full");
    const swap = vi.fn<SwapFile>().mockRejectedValue(refused("ENOSPC"));
    await expect(replaceFile(file, "x", swap)).rejects.toThrow("ENOSPC");
    expect(swap).toHaveBeenCalledTimes(1);
    await replaceFile(file, "after");
    expect(await readFile(file, "utf8")).toBe("after");
    expect(await readdir(dir)).toEqual(["full"]);
  });
});
