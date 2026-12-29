import "server-only";

import type { MessagingAdapter, SentMessage, TemplateParams } from "./adapter";

const graphVersion = "v21.0";

export function createMetaMessaging(config: {
  token: string;
  phoneNumberId: string;
  fetchImpl?: typeof fetch;
}): MessagingAdapter {
  const fetchImpl = config.fetchImpl ?? fetch;
  return {
    async send(
      templateId: string,
      to: string,
      params: TemplateParams,
    ): Promise<SentMessage> {
      const response = await fetchImpl(
        `https://graph.facebook.com/${graphVersion}/${config.phoneNumberId}/messages`,
        {
          method: "POST",
          headers: {
            authorization: `Bearer ${config.token}`,
            "content-type": "application/json",
          },
          body: JSON.stringify({
            messaging_product: "whatsapp",
            recipient_type: "individual",
            to,
            type: "template",
            template: {
              name: templateId,
              language: { code: "en" },
              components: [
                {
                  type: "body",
                  parameters: Object.entries(params).map(([name, text]) => ({
                    type: "text",
                    parameter_name: name,
                    text,
                  })),
                },
              ],
            },
          }),
        },
      );
      if (!response.ok) {
        throw new Error("WhatsApp did not accept the template.");
      }
      const body = (await response.json()) as {
        messages?: { id?: string }[];
      };
      const providerId = body.messages?.[0]?.id;
      if (!providerId) {
        throw new Error("WhatsApp did not accept the template.");
      }
      return { providerId, costPaise: null };
    },
  };
}
