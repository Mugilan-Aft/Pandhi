import "server-only";

import { attachDatabasePool } from "@vercel/functions";
import { Pool } from "pg";

let pool: Pool | null = null;

/**
 * Server-only Postgres pool on the pooled DATABASE_URL (PgBouncer). It
 * connects as the database owner, so only trusted server code may use it,
 * for the work the old service-role key did: public token RPCs, the message
 * queue, webhooks and cron jobs.
 */
export function getPool(): Pool {
  if (!pool) {
    const connectionString = process.env.DATABASE_URL;
    if (!connectionString) {
      throw new Error(
        "Missing or invalid environment: DATABASE_URL. Copy .env.example to .env.local and set every value.",
      );
    }
    pool = new Pool({
      // Neon URLs say sslmode=require; verify-full keeps the same checks
      // without pg's deprecation warning.
      connectionString: connectionString.replace(
        "sslmode=require",
        "sslmode=verify-full",
      ),
      max: 5,
      idleTimeoutMillis: 10_000,
    });
    // An idle connection error (the compute scaled to zero) must not crash
    // the server.
    pool.on("error", (error) => {
      console.error("[db] idle client error", error.message);
    });
    // On Vercel, close idle clients before a suspended function is frozen.
    attachDatabasePool(pool);
  }
  return pool;
}
