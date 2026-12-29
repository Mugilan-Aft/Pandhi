import { expect, it, vi } from "vitest";

import { IntegrationError } from "@/integrations/errors";
import { isIntegrationOn } from "@/integrations/flags";
import {
  signBillLink,
  verifyBillLink,
} from "@/integrations/messaging/bill-link";
import { createMetaMessaging } from "@/integrations/messaging/meta";
import {
  clearMockDeliveries,
  mockDeliveries,
  mockMessaging,
} from "@/integrations/messaging/mock";
import { paytmAdapter } from "@/integrations/payments/paytm";
import { phonepeAdapter } from "@/integrations/payments/phonepe";

vi.mock("server-only", () => ({}));

it("stays off when every integration flag is disabled", () => {
  const flags = [
    { key: "whatsapp", enabled: false },
    { key: "razorpay", enabled: false },
    { key: "phonepe", enabled: false },
    { key: "paytm", enabled: false },
    { key: "aggregators", enabled: false },
  ];
  expect(
    flags.every((flag) => !isIntegrationOn(flags, flag.key as "whatsapp")),
  ).toBe(true);
  expect(isIntegrationOn(flags, "whatsapp")).toBe(false);
  expect(
    isIntegrationOn([{ key: "whatsapp", enabled: true }], "whatsapp"),
  ).toBe(true);
});

it("queues a mock WhatsApp template without calling the network", async () => {
  clearMockDeliveries();
  const sent = await mockMessaging.send("ebill", "919000000001", {
    url: "https://pos.example/b/abc",
    bill_no: "HC/2026-27/000009",
  });
  expect(sent.costPaise).toBe(0);
  expect(mockDeliveries()).toEqual([
    {
      templateId: "ebill",
      to: "919000000001",
      params: {
        url: "https://pos.example/b/abc",
        bill_no: "HC/2026-27/000009",
      },
    },
  ]);
});

it("sends a Meta template message and not a document", async () => {
  const fetchImpl = vi.fn(async () => {
    return new Response(JSON.stringify({ messages: [{ id: "wamid.1" }] }), {
      status: 200,
    });
  });
  const meta = createMetaMessaging({
    token: "token",
    phoneNumberId: "123",
    fetchImpl,
  });
  const sent = await meta.send("ebill", "919000000001", {
    url: "https://pos.example/b/abc",
  });
  expect(sent).toEqual({ providerId: "wamid.1", costPaise: null });
  const calls = fetchImpl.mock.calls as unknown as [string, RequestInit][];
  const body = JSON.parse(String(calls[0]?.[1].body));
  expect(body.type).toBe("template");
  expect(body.template.name).toBe("ebill");
  expect(JSON.stringify(body)).not.toContain("document");
});

it("signs a bill link and rejects a tampered expiry", () => {
  const token = "a".repeat(64);
  const expiresAt = "2026-12-01T00:00:00.000Z";
  const signature = signBillLink(token, expiresAt, "bill-link-secret");
  expect(verifyBillLink(token, expiresAt, signature, "bill-link-secret")).toBe(
    true,
  );
  expect(
    verifyBillLink(
      token,
      "2027-12-01T00:00:00.000Z",
      signature,
      "bill-link-secret",
    ),
  ).toBe(false);
});

it("leaves PhonePe and Paytm unconfigured", async () => {
  await expect(
    phonepeAdapter.createOrder({
      amountPaise: 100,
      receipt: "HC/1",
      billId: "11111111-1111-4111-8111-111111111111",
    }),
  ).rejects.toBeInstanceOf(IntegrationError);
  await expect(
    paytmAdapter.refund({
      providerPaymentId: "pay",
      amountPaise: 100,
      reason: "test",
    }),
  ).rejects.toMatchObject({ code: "NOT_CONFIGURED" });
});
