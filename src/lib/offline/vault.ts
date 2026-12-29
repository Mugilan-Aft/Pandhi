import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { readFile, rm } from "node:fs/promises";
import path from "node:path";

import { replaceFile } from "@/lib/files/replace-file";

/**
 * Encrypted files for the desktop till (docs/desktop-offline.md). The key is
 * sealed by Windows for this user on this PC; a copied folder cannot be read.
 */

export type KeySealer = {
  seal(plain: Buffer): Promise<Buffer>;
  open(sealed: Buffer): Promise<Buffer>;
};

const KEY_FILE = "vault.key";
const KEY_BYTES = 32;
const IV_BYTES = 12;
const TAG_BYTES = 16;
const NAME = /^[a-z0-9-]{1,80}$/;

export type Vault = {
  read<T>(name: string): Promise<T | null>;
  write(name: string, value: unknown): Promise<void>;
  /** Deletes every file, the key included. */
  clear(): Promise<void>;
};

export function createVault(dir: string, sealer: KeySealer): Vault {
  let key: Promise<Buffer> | null = null;

  const replace = (name: string, bytes: Buffer) =>
    replaceFile(path.join(dir, name), bytes);

  async function loadKey(): Promise<Buffer> {
    const sealed = await readFile(path.join(dir, KEY_FILE)).catch(() => null);
    if (sealed) {
      try {
        const plain = await sealer.open(sealed);
        if (plain.length === KEY_BYTES) {
          return plain;
        }
      } catch {
        // Another PC or Windows user, or a damaged file: start again. The old
        // files cannot be opened with the new key, which is the point.
      }
    }
    const fresh = randomBytes(KEY_BYTES);
    await replace(KEY_FILE, await sealer.seal(fresh));
    return fresh;
  }

  function currentKey(): Promise<Buffer> {
    key ??= loadKey().catch((error: unknown) => {
      key = null;
      throw error;
    });
    return key;
  }

  const fileName = (name: string) => {
    if (!NAME.test(name)) {
      throw new Error("Bad vault file name");
    }
    return `${name}.bin`;
  };

  return {
    async read<T>(name: string): Promise<T | null> {
      const bytes = await readFile(path.join(dir, fileName(name))).catch(
        () => null,
      );
      if (!bytes || bytes.length <= IV_BYTES + TAG_BYTES) {
        return null;
      }
      try {
        const decipher = createDecipheriv(
          "aes-256-gcm",
          await currentKey(),
          bytes.subarray(0, IV_BYTES),
        );
        // The name is authenticated, so files cannot be swapped around.
        decipher.setAAD(Buffer.from(name));
        decipher.setAuthTag(bytes.subarray(IV_BYTES, IV_BYTES + TAG_BYTES));
        const plain = Buffer.concat([
          decipher.update(bytes.subarray(IV_BYTES + TAG_BYTES)),
          decipher.final(),
        ]);
        return JSON.parse(plain.toString("utf8")) as T;
      } catch {
        return null;
      }
    },
    async write(name, value) {
      const iv = randomBytes(IV_BYTES);
      const cipher = createCipheriv("aes-256-gcm", await currentKey(), iv);
      cipher.setAAD(Buffer.from(name));
      const body = Buffer.concat([
        cipher.update(Buffer.from(JSON.stringify(value), "utf8")),
        cipher.final(),
      ]);
      await replace(
        fileName(name),
        Buffer.concat([iv, cipher.getAuthTag(), body]),
      );
    },
    async clear() {
      key = null;
      await rm(dir, { recursive: true, force: true });
    },
  };
}
