import "server-only";

import type { Database, Json } from "@/lib/db/database.types";
import { getPool } from "@/lib/db/pool";

type AppFunctions = Database["app"]["Functions"];
type AppFunctionName = keyof AppFunctions & string;

export type AdminResult<T> =
  | { data: T; error: null }
  | { data: null; error: { message: string; code: string | null } };

type Signature = { names: string[]; types: string[] };
const signatures = new Map<string, Signature>();

const IDENTIFIER = /^[a-z_][a-z0-9_]*$/;

/** Argument names and types of app.<name>, read once from pg_proc. */
async function signatureOf(name: string): Promise<Signature> {
  const known = signatures.get(name);
  if (known) {
    return known;
  }
  const { rows } = await getPool().query<{
    names: string[] | null;
    types: string[];
  }>(
    `select p.proargnames as names,
            array(select format_type(t, null) from unnest(p.proargtypes) as t) as types
       from pg_catalog.pg_proc as p
       join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
      where n.nspname = 'app' and p.proname = $1`,
    [name],
  );
  if (rows.length !== 1) {
    throw new Error(`app.${name} is missing or overloaded`);
  }
  const row = rows[0];
  const signature = {
    names: (row.names ?? []).slice(0, row.types.length),
    types: row.types,
  };
  signatures.set(name, signature);
  return signature;
}

/**
 * Calls app.<name>(...) as the database owner, the way the Data API would
 * (named arguments, a JSON result), for server code that has no user session.
 */
export async function adminRpc<Name extends AppFunctionName>(
  name: Name,
  // Loosely typed like the old untyped service client: callers pass null for
  // optional arguments, which the generated Args types do not express.
  args: Record<string, unknown> = {},
): Promise<AdminResult<AppFunctions[Name]["Returns"]>> {
  try {
    if (!IDENTIFIER.test(name)) {
      throw new Error("Invalid function name");
    }
    const { names, types } = await signatureOf(name);
    const given = args;
    const values: unknown[] = [];
    const parts: string[] = [];
    names.forEach((argName, index) => {
      if (!(argName in given) || !IDENTIFIER.test(argName)) {
        return;
      }
      const value = given[argName];
      values.push(
        value !== null && typeof value === "object"
          ? JSON.stringify(value)
          : value,
      );
      parts.push(`${argName} => $${values.length}::${types[index]}`);
    });
    const { rows } = await getPool().query<{ result: Json }>(
      `select to_jsonb(app.${name}(${parts.join(", ")})) as result`,
      values,
    );
    return {
      data: rows[0]?.result as AppFunctions[Name]["Returns"],
      error: null,
    };
  } catch (error) {
    const code =
      error &&
      typeof error === "object" &&
      "code" in error &&
      typeof error.code === "string"
        ? error.code
        : null;
    return {
      data: null,
      error: {
        message: error instanceof Error ? error.message : String(error),
        code,
      },
    };
  }
}
