/**
 * Tells other tabs on this computer that the signed-in user changed (a
 * sign-in or a sign-out). They reload, so they pick up
 * the new session cookie instead of refreshing the old one.
 */

export const AUTH_CHANNEL = "auth-changed";

export type AuthChangedMessage =
  { type: "signed-in"; userId: string } | { type: "signed-out" };

/** Whether a tab showing `currentUserId` must reload for this message. */
export function needsReload(message: unknown, currentUserId: string): boolean {
  if (!message || typeof message !== "object") {
    return false;
  }
  const value = message as { type?: unknown; userId?: unknown };
  if (value.type === "signed-out") {
    return true;
  }
  return (
    value.type === "signed-in" &&
    typeof value.userId === "string" &&
    value.userId !== currentUserId
  );
}

export function announceAuthChange(message: AuthChangedMessage): void {
  if (typeof BroadcastChannel === "undefined") {
    return;
  }
  const channel = new BroadcastChannel(AUTH_CHANNEL);
  channel.postMessage(message);
  channel.close();
}
