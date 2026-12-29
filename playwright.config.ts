import { defineConfig, devices } from "@playwright/test";

import { e2eEnv } from "./e2e/test-env";

// Specs run only against a Neon test branch (.env.e2e), never production.
const testBranch = e2eEnv();

export default defineConfig({
  testDir: "e2e",
  fullyParallel: false,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 2 : 0,
  workers: 1,
  reporter: process.env.CI ? [["list"], ["html", { open: "never" }]] : "list",
  timeout: 60_000,
  updateSnapshots: "missing",
  expect: { timeout: 20_000 },
  use: {
    baseURL: "http://127.0.0.1:3100",
  },
  webServer: {
    command: "node e2e/with-test-env.mjs pnpm exec next start --port 3100",
    url: "http://127.0.0.1:3100/api/health",
    reuseExistingServer: false,
    timeout: 120_000,
    env: testBranch ?? {},
  },
  projects: [
    {
      name: "chromium",
      use: { ...devices["Desktop Chrome"] },
    },
  ],
});
