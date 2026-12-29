import "server-only";

import { Client } from "pg";

import { checkSchema, type SchemaCheck } from "@/lib/schema-version";

/** A known answer is refreshed after a minute; an unknown one sooner. */
const KNOWN_TTL_MS = 60_000;
const UNKNOWN_TTL_MS = 10_000;
const TIMEOUT_MS = 4_000;

let cached: { check: SchemaCheck; at: number } | null = null;
let inFlight: Promise<SchemaCheck> | null = null;

/**
 * One short-lived connection, never the shared pool: on a bad network a
 * check that hangs must not hold one of the pool's few connections. Connect
 * and query both give up after four seconds, and the client is always closed.
 */
async function readLiveSchema(): Promise<number | null> {
  const connectionString = process.env.DATABASE_URL;
  if (!connectionString) {
    return null;
  }
  const client = new Client({
    connectionString: connectionString.replace(
      "sslmode=require",
      "sslmode=verify-full",
    ),
    connectionTimeoutMillis: TIMEOUT_MS,
    query_timeout: TIMEOUT_MS,
  });
  // A dropped connection after the answer must not crash the server.
  client.on("error", () => {});
  try {
    await client.connect();
    const { rows } = await client.query<{ version: number }>(
      "select app.schema_version() as version",
    );
    const version = rows[0]?.version;
    return typeof version === "number" ? version : null;
  } catch (error) {
    // Undefined function: a database from before schema versions, which is
    // version 0. Anything else (offline, DNS, timeout) is unknown.
    return (error as { code?: string }).code === "42883" ? 0 : null;
  } finally {
    await client.end().catch(() => {});
  }
}

function refresh(): Promise<SchemaCheck> {
  inFlight ??= readLiveSchema()
    .then((live) => {
      const check = checkSchema(live);
      cached = { check, at: Date.now() };
      return check;
    })
    .finally(() => {
      inFlight = null;
    });
  return inFlight;
}

/**
 * The database's schema against this build's REQUIRED_SCHEMA. Never throws.
 * The first call waits (instrumentation starts it, and `/api/schema` needs a
 * real answer). Later calls answer from memory and refresh in the background.
 * "unknown" lets the till run.
 */
export async function getSchemaCheck(now = Date.now()): Promise<SchemaCheck> {
  if (!cached) {
    return refresh();
  }
  const ttl = cached.check.state === "unknown" ? UNKNOWN_TTL_MS : KNOWN_TTL_MS;
  if (now - cached.at >= ttl) {
    void refresh();
  }
  return cached.check;
}

/**
 * What the staff screens may read while rendering. Never waits on the
 * network: a cold or slow database is "unknown" until the background check
 * finishes, so sign-in and the first paint are not held for it.
 */
export function schemaCheckSnapshot(now = Date.now()): SchemaCheck {
  if (!cached) {
    void refresh();
    return checkSchema(null);
  }
  const ttl = cached.check.state === "unknown" ? UNKNOWN_TTL_MS : KNOWN_TTL_MS;
  if (now - cached.at >= ttl) {
    void refresh();
  }
  return cached.check;
}
