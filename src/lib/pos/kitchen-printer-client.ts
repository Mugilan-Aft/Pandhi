import { whileBlocking } from "@/lib/desktop/update-blockers";
import type { KotQueueStatus, KotRequest } from "@/lib/pos/kot-queue";

/** The desktop till prints KOTs itself, through its local server's queue. */
export const TILL_PRINTS_KOTS = process.env.NEXT_PUBLIC_DATA_API_PROXY === "1";

/** Null when the queue could not be asked (the server is busy or restarting). */
export async function runKotQueue(
  request: KotRequest = {},
): Promise<KotQueueStatus | null> {
  try {
    // An update waits while KOTs print (docs/desktop-updates.md).
    const response = await whileBlocking("printing", () =>
      fetch("/api/print/kot", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(request),
      }),
    );
    return response.ok ? ((await response.json()) as KotQueueStatus) : null;
  } catch {
    return null;
  }
}

export async function reprintKot(
  kotId: string,
): Promise<{ error: string | null }> {
  const status = await runKotQueue({ reprint: kotId });
  return {
    error: !status
      ? "The KOT could not be printed."
      : status.state === "off"
        ? "KOT printing is switched off in Settings."
        : status.message,
  };
}
