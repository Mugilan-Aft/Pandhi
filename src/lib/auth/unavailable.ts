/**
 * Thrown when sign-in cannot be checked because a service is unreachable.
 * The staff error page shows "Reconnecting..." and retries; the cashier is
 * not signed out.
 */
export class AuthUnavailableError extends Error {
  constructor(cause: string) {
    super(`AUTH_UNAVAILABLE: ${cause}`);
    this.name = "AuthUnavailableError";
  }
}
