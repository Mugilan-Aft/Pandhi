export function logAuthEvent(entry: {
  /** kept: a session the proxy or a page kept through an auth outage. */
  event: "redirect" | "forbidden" | "kept";
  path: string;
  role: string | null;
  reason: string;
  /** The exact error behind the decision, for counting causes. */
  cause?: string;
}) {
  console.info(
    JSON.stringify({
      scope: "auth",
      event: entry.event,
      path: entry.path,
      role: entry.role,
      reason: entry.reason,
      ...(entry.cause ? { cause: entry.cause } : {}),
    }),
  );
}
