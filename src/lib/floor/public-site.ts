/** A guest's phone can open it: a web address that is not this computer. */
export function isPublicSite(url: string): boolean {
  try {
    const { protocol, hostname } = new URL(url);
    return (
      /^https?:$/.test(protocol) &&
      !/^(localhost|127\.|0\.0\.0\.0|\[::1?\])/i.test(hostname)
    );
  } catch {
    return false;
  }
}

/**
 * Why a desktop build must stop. The address is fixed into the app when it is
 * built, so a till built without it could not make one usable table QR.
 */
export function desktopBuildProblem(
  env: Record<string, string | undefined>,
): string | null {
  return env.DESKTOP_BUILD === "1" &&
    !isPublicSite(env.NEXT_PUBLIC_APP_URL?.trim() ?? "")
    ? "Desktop build stopped: set NEXT_PUBLIC_APP_URL in .env to the public address of the guest menu (https://…). Without it, table QR codes would point at the till itself."
    : null;
}
