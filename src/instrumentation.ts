export async function register() {
  if (process.env.NEXT_RUNTIME === "nodejs") {
    const { getServerEnv } = await import("@/lib/env.server");
    getServerEnv();
    const { hostsOf, installDnsFallback, parseDnsServers } =
      await import("@/lib/dns-fallback");
    const active = installDnsFallback(
      parseDnsServers(process.env.DNS_FALLBACK_SERVERS),
      hostsOf([
        process.env.DATABASE_URL,
        process.env.NEON_AUTH_BASE_URL,
        process.env.NEON_DATA_API_URL,
        process.env.NEON_REALTIME_URL,
        process.env.AWS_ENDPOINT_URL_S3,
      ]),
      { lastGoodFile: process.env.DNS_LAST_GOOD_FILE || undefined },
    );
    // The desktop till (where the fallback is on by default) checks its
    // path to Neon at start and names the cause in the Reconnecting banner.
    if (active) {
      const { startNetworkSelfTest } = await import("@/lib/network-self-test");
      startNetworkSelfTest(process.env);
    }
    // Is the database new enough for this build? The staff screens refuse
    // to run on an older one (docs/desktop-updates.md). Not awaited: start-up
    // must not wait for the network.
    const { getSchemaCheck } = await import("@/lib/schema-status");
    void getSchemaCheck().then((check) => {
      if (check.state === "pending") {
        console.error(
          `[schema] database schema ${check.live} is older than this build needs (${check.required}); staff screens show "Server update pending"`,
        );
      } else if (check.state === "ok") {
        console.log(
          `[schema] database schema ${check.live}, needs ${check.required}: ok`,
        );
      } else {
        console.warn(
          `[schema] could not read the database schema (needs ${check.required}); retrying in the background`,
        );
      }
    });
  }
}
