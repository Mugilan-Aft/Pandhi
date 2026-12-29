import "server-only";

import type { MessagingAdapter } from "./adapter";
import { createMetaMessaging } from "./meta";
import { mockMessaging } from "./mock";

export function messagingAdapterFromEnv(): MessagingAdapter | null {
  if (process.env.WHATSAPP_PROVIDER === "mock") {
    return mockMessaging;
  }
  if (process.env.WHATSAPP_PROVIDER !== "meta") {
    return null;
  }
  const token = process.env.WHATSAPP_TOKEN;
  const phoneNumberId = process.env.WHATSAPP_PHONE_NUMBER_ID;
  if (!token || !phoneNumberId) {
    return null;
  }
  return createMetaMessaging({ token, phoneNumberId });
}

export function whatsappPhone(phone: string): string {
  const digits = phone.replace(/\D/g, "");
  if (digits.length === 10) {
    return `91${digits}`;
  }
  return digits;
}
