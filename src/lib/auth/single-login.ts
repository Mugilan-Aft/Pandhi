/** Single shared login credentials and signed session cookie for Pandhi. */
export const SINGLE_LOGIN_COOKIE = "pandhi_session";
export const SINGLE_LOGIN_EMAIL = "pandhi123@gmail.com";
export const SINGLE_LOGIN_PASSWORD = "Pandhi@123";

export const SINGLE_LOGIN_USER_ID = "931e5b7f-fd69-4162-a19e-06a44143d082";
export const SINGLE_LOGIN_RESTAURANT_ID =
  "00000000-0000-0000-0000-000000000001";

const DEFAULT_TTL_SECONDS = 60 * 60 * 24 * 7;

function signingSecret(): string {
  const secret =
    process.env.AUTH_SECRET || process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (secret && secret.length > 0) {
    return secret;
  }
  if (process.env.NODE_ENV === "production") {
    throw new Error(
      "Missing AUTH_SECRET or SUPABASE_SERVICE_ROLE_KEY for session signing.",
    );
  }
  return "pandhi-dev-session-secret";
}

async function importHmacKey(): Promise<CryptoKey> {
  const keyBytes = new TextEncoder().encode(signingSecret());
  return globalThis.crypto.subtle.importKey(
    "raw",
    keyBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign", "verify"],
  );
}

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

function fromHex(hex: string): Uint8Array<ArrayBuffer> | null {
  if (hex.length === 0 || hex.length % 2 !== 0 || !/^[0-9a-f]+$/i.test(hex)) {
    return null;
  }
  const bytes = new Uint8Array(new ArrayBuffer(hex.length / 2));
  for (let i = 0; i < hex.length; i += 2) {
    bytes[i / 2] = Number.parseInt(hex.slice(i, i + 2), 16);
  }
  return bytes;
}

export function isValidSingleLogin(email: string, password: string): boolean {
  return (
    email.trim().toLowerCase() === SINGLE_LOGIN_EMAIL &&
    password === SINGLE_LOGIN_PASSWORD
  );
}

export async function createSingleLoginToken(
  ttlSeconds: number = DEFAULT_TTL_SECONDS,
): Promise<string> {
  const expiresAt = String(Date.now() + ttlSeconds * 1000);
  const key = await importHmacKey();
  const sig = await globalThis.crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(expiresAt),
  );
  return `${expiresAt}.${toHex(sig)}`;
}

export async function verifySingleLoginToken(
  token: string | undefined | null,
): Promise<boolean> {
  if (!token) {
    return false;
  }
  const dot = token.indexOf(".");
  if (dot <= 0) {
    return false;
  }
  const expiresAtStr = token.slice(0, dot);
  const sigHex = token.slice(dot + 1);
  const expiresAt = Number(expiresAtStr);
  if (!Number.isFinite(expiresAt) || expiresAt <= Date.now()) {
    return false;
  }
  const sigBytes = fromHex(sigHex);
  if (!sigBytes) {
    return false;
  }
  try {
    const key = await importHmacKey();
    return await globalThis.crypto.subtle.verify(
      "HMAC",
      key,
      sigBytes,
      new TextEncoder().encode(expiresAtStr),
    );
  } catch {
    return false;
  }
}
