/**
 * The email that last signed in on this computer, so the next sign-in needs
 * only the password. Only the email, only in this browser; never a password.
 */
const KEY = "pos:last-email";

export function rememberedEmail(storage?: Pick<Storage, "getItem">): string {
  try {
    const value = (storage ?? window.localStorage).getItem(KEY) ?? "";
    return value.length <= 254 ? value : "";
  } catch {
    return "";
  }
}

export function rememberEmail(
  email: string,
  storage?: Pick<Storage, "setItem">,
): void {
  try {
    (storage ?? window.localStorage).setItem(KEY, email.trim());
  } catch {
    // Private browsing or a full disk: the email is typed next time.
  }
}
