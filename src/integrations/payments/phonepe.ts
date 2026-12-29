import { IntegrationError } from "@/integrations/errors";

import type { PaymentProviderAdapter } from "./adapter";

export const phonepeAdapter: PaymentProviderAdapter = {
  code: "phonepe",
  async createOrder() {
    throw new IntegrationError();
  },
  async refund() {
    throw new IntegrationError();
  },
};
