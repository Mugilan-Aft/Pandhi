import "server-only";

import { z } from "zod";

import { IntegrationError } from "@/integrations/errors";
import { adminRpc } from "@/lib/db/admin";

import type { TemplateParams } from "./adapter";
import { messagingAdapterFromEnv } from "./select";

const claimedSchema = z.object({
  id: z.uuid(),
  templateId: z.string().min(1),
  to: z.string().min(1),
  params: z.record(z.string(), z.string()),
});

function templateParams(value: unknown): TemplateParams {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return {};
  }
  const params: TemplateParams = {};
  for (const [key, item] of Object.entries(value)) {
    if (typeof item === "string") {
      params[key] = item;
    }
  }
  return params;
}

export async function processMessageQueue(limit = 10): Promise<number> {
  const claimed = await adminRpc("claim_due_messages", {
    p_limit: limit,
  });
  if (claimed.error || !Array.isArray(claimed.data)) {
    return 0;
  }
  const adapter = messagingAdapterFromEnv();
  let delivered = 0;
  for (const row of claimed.data) {
    const parsed = claimedSchema.safeParse({
      ...(typeof row === "object" && row ? row : {}),
      params: templateParams(
        typeof row === "object" && row && "params" in row ? row.params : {},
      ),
    });
    if (!parsed.success) {
      continue;
    }
    if (!adapter) {
      await adminRpc("finish_message", {
        p_id: parsed.data.id,
        p_status: "failed",
        p_provider_id: null,
        p_cost_paise: null,
        p_error: "NOT_CONFIGURED",
      });
      continue;
    }
    try {
      const sent = await adapter.send(
        parsed.data.templateId,
        parsed.data.to,
        parsed.data.params,
      );
      await adminRpc("finish_message", {
        p_id: parsed.data.id,
        p_status: "sent",
        p_provider_id: sent.providerId,
        p_cost_paise: sent.costPaise,
        p_error: null,
      });
      delivered += 1;
    } catch (error) {
      await adminRpc("finish_message", {
        p_id: parsed.data.id,
        p_status: "failed",
        p_provider_id: null,
        p_cost_paise: null,
        p_error:
          error instanceof IntegrationError
            ? "NOT_CONFIGURED"
            : "delivery failed",
      });
    }
  }
  return delivered;
}
