import type { MessagingAdapter, SentMessage, TemplateParams } from "./adapter";

export type MockDelivery = {
  templateId: string;
  to: string;
  params: TemplateParams;
};

const sent: MockDelivery[] = [];

export const mockMessaging: MessagingAdapter = {
  async send(
    templateId: string,
    to: string,
    params: TemplateParams,
  ): Promise<SentMessage> {
    sent.push({ templateId, to, params });
    return { providerId: `mock-${sent.length}`, costPaise: 0 };
  },
};

export function mockDeliveries(): readonly MockDelivery[] {
  return sent;
}

export function clearMockDeliveries(): void {
  sent.length = 0;
}
