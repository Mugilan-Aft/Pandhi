export const integrationFlags = [
  "whatsapp",
  "razorpay",
  "phonepe",
  "paytm",
  "aggregators",
] as const;

export type IntegrationFlag = (typeof integrationFlags)[number];

export function isIntegrationOn(
  flags: readonly { key: string; enabled: boolean }[],
  key: IntegrationFlag,
): boolean {
  return flags.some((flag) => flag.key === key && flag.enabled);
}
