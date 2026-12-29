import pg from "pg";

import type { Database } from "../src/lib/db/database.types";
import { e2eEnv } from "./test-env";

/**
 * Test-only reads and fixes on the e2e branch, straight through Postgres as
 * the branch owner (RLS does not apply). A small subset of the Data API's
 * query builder, so specs read the same as the app's queries.
 */
type Tables = Database["public"]["Tables"];
type Row<T extends keyof Tables> = Tables[T]["Row"];
type Result<T> = { data: T | null; error: { message: string } | null };

// bigint money columns come back as JavaScript numbers in tests.
pg.types.setTypeParser(20, (value) => Number(value));

let pool: pg.Pool | undefined;

function getPool(): pg.Pool {
  const env = e2eEnv();
  if (!env) {
    throw new Error("No Neon test branch configured (.env.e2e)");
  }
  pool ??= new pg.Pool({ connectionString: env.DATABASE_URL, max: 2 });
  return pool;
}

async function run<T>(text: string, values: unknown[]): Promise<Result<T>> {
  try {
    const result = await getPool().query(text, values);
    return { data: result.rows as T, error: null };
  } catch (error) {
    return {
      data: null,
      error: {
        message: error instanceof Error ? error.message : String(error),
      },
    };
  }
}

const ident = (name: string) => `"${name.replace(/"/g, '""')}"`;

class Query<T extends keyof Tables, Out> implements PromiseLike<Result<Out>> {
  private columns = "*";
  private filters: string[] = [];
  private values: unknown[] = [];
  private ordering = "";
  private limitTo = "";
  private changes: Record<string, unknown> | undefined;
  private mode: "many" | "single" | "maybe" = "many";

  constructor(private readonly table: T) {}

  select(columns: string): Query<T, Row<T>[]> {
    this.columns = columns
      .split(",")
      .map((column) => ident(column.trim()))
      .join(", ");
    return this as unknown as Query<T, Row<T>[]>;
  }

  update(changes: Partial<Tables[T]["Update"]>): Query<T, null> {
    this.changes = changes;
    return this as unknown as Query<T, null>;
  }

  async insert(row: Tables[T]["Insert"]): Promise<Result<null>> {
    const entries = Object.entries(row);
    const result = await run<unknown>(
      `insert into public.${ident(this.table)} (${entries
        .map(([column]) => ident(column))
        .join(", ")}) values (${entries
        .map(([, value]) => this.param(value))
        .join(", ")})`,
      this.values,
    );
    return { data: null, error: result.error };
  }

  private param(value: unknown): string {
    this.values.push(value);
    return `$${this.values.length}`;
  }

  eq(column: string, value: unknown): this {
    this.filters.push(`${ident(column)} = ${this.param(value)}`);
    return this;
  }

  is(column: string, value: null): this {
    void value;
    this.filters.push(`${ident(column)} is null`);
    return this;
  }

  not(column: string, operator: "is", value: null): this {
    void operator;
    void value;
    this.filters.push(`${ident(column)} is not null`);
    return this;
  }

  /** Only `a.eq.x,b.eq.y`. */
  or(expression: string): this {
    const parts = expression.split(",").map((part) => {
      const [column, operator, ...rest] = part.split(".");
      if (operator !== "eq") {
        throw new Error(`Unsupported filter: ${part}`);
      }
      return `${ident(column)}::text = ${this.param(rest.join("."))}`;
    });
    this.filters.push(`(${parts.join(" or ")})`);
    return this;
  }

  order(column: string, options: { ascending?: boolean } = {}): this {
    this.ordering = ` order by ${ident(column)} ${options.ascending === false ? "desc" : "asc"}`;
    return this;
  }

  limit(count: number): this {
    this.limitTo = ` limit ${Math.trunc(count)}`;
    return this;
  }

  single(): Query<T, Row<T>> {
    this.mode = "single";
    return this as unknown as Query<T, Row<T>>;
  }

  maybeSingle(): Query<T, Row<T>> {
    this.mode = "maybe";
    return this as unknown as Query<T, Row<T>>;
  }

  private async execute(): Promise<Result<Out>> {
    const where = this.filters.length
      ? ` where ${this.filters.join(" and ")}`
      : "";
    const table = `public.${ident(this.table)}`;
    if (this.changes) {
      const sets = Object.entries(this.changes)
        .map(([column, value]) => `${ident(column)} = ${this.param(value)}`)
        .join(", ");
      const result = await run<unknown>(
        `update ${table} set ${sets}${where}`,
        this.values,
      );
      return { data: null, error: result.error };
    }
    const result = await run<Row<T>[]>(
      `select ${this.columns} from ${table}${where}${this.ordering}${this.limitTo}`,
      this.values,
    );
    if (result.error || this.mode === "many") {
      return result as Result<Out>;
    }
    const rows = result.data ?? [];
    if (rows.length > 1 || (this.mode === "single" && rows.length === 0)) {
      return {
        data: null,
        error: { message: `Expected one row, got ${rows.length}` },
      };
    }
    return { data: (rows[0] ?? null) as Out, error: null };
  }

  then<A = Result<Out>, B = never>(
    onFulfilled?: ((value: Result<Out>) => A | PromiseLike<A>) | null,
    onRejected?: ((reason: unknown) => B | PromiseLike<B>) | null,
  ): PromiseLike<A | B> {
    return this.execute().then(onFulfilled, onRejected);
  }
}

export function testDb() {
  return {
    from<T extends keyof Tables>(table: T) {
      return new Query<T, Row<T>[]>(table);
    },
    schema(schema: "app") {
      return {
        /** Calls app.<name>(arg => value, ...) as the branch owner. */
        async rpc(name: string, args: Record<string, unknown> = {}) {
          const names = Object.keys(args);
          const call = names
            .map((arg, index) => `${ident(arg)} => $${index + 1}`)
            .join(", ");
          const result = await run<{ result: unknown }[]>(
            `select to_jsonb(${ident(schema)}.${ident(name)}(${call})) as result`,
            names.map((arg) => args[arg]),
          );
          return {
            data: result.data?.[0]?.result ?? null,
            error: result.error,
          };
        },
      };
    },
  };
}

export async function closeTestDb() {
  await pool?.end();
  pool = undefined;
}
