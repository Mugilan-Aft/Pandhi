export type OutboundChannel = "push" | "whatsapp" | "email";

export type OutboundNotice = {
  userId: string;
  title: string;
  body: string;
  action: string;
  channel: OutboundChannel;
};

/** Later push, WhatsApp, or email delivery plugs in here. In-app rows stay in Postgres. */
export type NotificationAdapter = {
  deliver(notice: OutboundNotice): Promise<void>;
};

const adapters: NotificationAdapter[] = [];

export function registerNotificationAdapter(adapter: NotificationAdapter) {
  adapters.push(adapter);
}

export function clearNotificationAdapters() {
  adapters.length = 0;
}

export async function dispatchOutbound(notices: readonly OutboundNotice[]) {
  await Promise.all(
    adapters.map((adapter) =>
      Promise.all(notices.map((notice) => adapter.deliver(notice))),
    ),
  );
}

export async function dispatchBillNotices(data: unknown): Promise<void> {
  if (!data || typeof data !== "object" || !("notifications" in data)) {
    return;
  }
  const list = (data as { notifications: unknown }).notifications;
  if (!Array.isArray(list)) {
    return;
  }
  const notices: OutboundNotice[] = [];
  for (const item of list) {
    if (!item || typeof item !== "object") {
      continue;
    }
    const row = item as Record<string, unknown>;
    if (
      typeof row.user_id !== "string" ||
      typeof row.title !== "string" ||
      typeof row.body !== "string"
    ) {
      continue;
    }
    notices.push({
      userId: row.user_id,
      title: row.title,
      body: row.body,
      action: typeof row.action === "string" ? row.action : "bill",
      channel: "push",
    });
  }
  await dispatchOutbound(notices);
}
