import { IntegrationError } from "@/integrations/errors";

import type { PaymentProviderAdapter } from "./adapter";

export const paytmAdapter: PaymentProviderAdapter = {
  code: "paytm",
  async createOrder() {
    throw new IntegrationError();
  },
  async refund() {
    throw new IntegrationError();
  },
};
