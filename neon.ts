import { defineConfig } from "@neon/config/v1";

export default defineConfig({
  // Declare your Neon services here
  preview: {
    realtime: true,
  },
  auth: true,
  // PostgREST-compatible API: the app's existing .from()/.rpc() calls keep
  // working, verified with Neon Auth JWTs, with RLS enforced in Postgres.
  dataApi: true,
  functions: {
    hello: { name: "Hello World", source: "./hello.ts" },
  },
  buckets: {
    // Menu photos are shown on the POS and the customer QR menu.
    menu: { access: "public_read" },
    // Wastage photos and expense receipts are staff-only.
    wastage: { access: "private" },
    "expense-attachments": { access: "private" },
  },
  // Branch policy: per-branch tuning
  branch: (branch) => {
    if (branch.isDefault) {
      // Default branch: no overrides, uses project defaults
      return {};
    }
    if (!branch.exists) {
      // New non-default branches: auto-expire
      // Run `neon checkout <name>` to create a new branch with these settings
      return { ttl: "7d" };
    }
    // Existing branch: no changes
    return {};
  },
});
