import { describe, expect, it } from "vitest";

import {
  clearNotificationAdapters,
  dispatchBillNotices,
  registerNotificationAdapter,
} from "@/lib/notifications/adapter";

describe("notification adapter", () => {
  it("delivers each database notice to a registered adapter", async () => {
    const seen: string[] = [];
    registerNotificationAdapter({
      async deliver(notice) {
        seen.push(`${notice.channel}:${notice.action}:${notice.userId}`);
      },
    });
    await dispatchBillNotices({
      notifications: [
        {
          user_id: "owner",
          title: "Bill voided",
          body: "HC/2026-27/000009",
          action: "voided",
        },
      ],
    });
    expect(seen).toEqual(["push:voided:owner"]);
    clearNotificationAdapters();
  });
});
