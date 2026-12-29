import { attachDatabasePool } from "@vercel/functions";
import { Pool } from "pg";

import { loadSharedEnv } from "@/lib/load-env";

let pool: Pool | null = null;

/** Owner connection. Only server routes may use it. The browser never sees it. */
export function getPool(): Pool {
  loadSharedEnv();
  if (!pool) {
    const connectionString = process.env.DATABASE_URL;
    if (!connectionString) {
      throw new Error("DATABASE_URL is not set.");
    }
    pool = new Pool({
      connectionString: connectionString.replace(
        "sslmode=require",
        "sslmode=verify-full",
      ),
      max: 5,
      idleTimeoutMillis: 10_000,
    });
    pool.on("error", (error) => {
      console.error("[db] idle client error", error.message);
    });
    attachDatabasePool(pool);
  }
  return pool;
}
