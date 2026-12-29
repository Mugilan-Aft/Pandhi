#!/usr/bin/env node
/**
 * Generates src/lib/db/database.types.ts from the Neon database: the
 * PostgREST `Database` type that the Data API client (@neon/postgrest-js)
 * uses, for the `public` and `app` schemas.
 *
 * Usage (after every migration):
 *   pnpm db:types
 *
 * Reads DATABASE_URL_UNPOOLED (falls back to DATABASE_URL) from the env.
 * Output is formatted with Prettier.
 */
import { execFileSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";

import pg from "pg";

const SCHEMAS = ["app", "public"];
const OUT = resolve(process.cwd(), "src/lib/db/database.types.ts");

const connectionString =
  process.env.DATABASE_URL_UNPOOLED ?? process.env.DATABASE_URL;
if (!connectionString) {
  console.error("Set DATABASE_URL_UNPOOLED (or DATABASE_URL).");
  process.exit(1);
}

const client = new pg.Client({
  connectionString: connectionString.replace(
    "sslmode=require",
    "sslmode=verify-full",
  ),
});
await client.connect();

const q = async (sql, params = []) => (await client.query(sql, params)).rows;

// ---------------------------------------------------------------- catalog
const enums = await q(
  `select n.nspname as schema, t.typname as name,
          array_agg(e.enumlabel::text order by e.enumsortorder) as labels
     from pg_type t
     join pg_enum e on e.enumtypid = t.oid
     join pg_namespace n on n.oid = t.typnamespace
    where n.nspname = any($1)
    group by 1, 2
    order by 2`,
  [SCHEMAS],
);
const enumByOid = new Map(
  (
    await q(
      `select t.oid::int as oid, n.nspname as schema, t.typname as name
         from pg_type t join pg_namespace n on n.oid = t.typnamespace
        where t.typtype = 'e'`,
    )
  ).map((row) => [row.oid, row]),
);

const relations = await q(
  `select c.oid::int as oid, n.nspname as schema, c.relname as name, c.relkind as kind
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = any($1) and c.relkind in ('r', 'p', 'v', 'm')
    order by c.relname`,
  [SCHEMAS],
);
const relationByOid = new Map(relations.map((row) => [row.oid, row]));

const columns = await q(
  `select a.attrelid::int as rel, a.attnum as num, a.attname as name,
          a.atttypid::int as type, a.attndims as dims, a.attnotnull as notnull,
          a.atthasdef as hasdef, a.attidentity as identity, a.attgenerated as generated
     from pg_attribute a
     join pg_class c on c.oid = a.attrelid
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = any($1) and c.relkind in ('r', 'p', 'v', 'm')
      and a.attnum > 0 and not a.attisdropped
    order by a.attname`,
  [SCHEMAS],
);

const types = new Map(
  (
    await q(
      `select t.oid::int as oid, t.typname as name, t.typtype as kind,
              t.typelem::int as elem, t.typcategory as category,
              t.typrelid::int as relid, t.typbasetype::int as base
         from pg_type t`,
    )
  ).map((row) => [row.oid, row]),
);

const foreignKeys = await q(
  `select con.conname as name, con.conrelid::int as rel, con.confrelid::int as ref,
          array(select a.attname::text from unnest(con.conkey) with ordinality k(attnum, ord)
                  join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.attnum
                 order by k.ord) as cols,
          array(select a.attname::text from unnest(con.confkey) with ordinality k(attnum, ord)
                  join pg_attribute a on a.attrelid = con.confrelid and a.attnum = k.attnum
                 order by k.ord) as refcols,
          exists (
            select 1 from pg_index i
             where i.indrelid = con.conrelid and i.indisunique and i.indpred is null
               and (select array_agg(x order by x) from unnest(i.indkey::int2[]) x)
                 = (select array_agg(x order by x) from unnest(con.conkey) x)
          ) as one_to_one
     from pg_constraint con
     join pg_class c on c.oid = con.conrelid
     join pg_namespace n on n.oid = c.relnamespace
    where con.contype = 'f' and n.nspname = any($1)
    order by con.conname`,
  [SCHEMAS],
);

// View column -> base table column, to carry NOT NULL and foreign keys.
// View column -> base table column, read from the view's stored query tree
// (each output column records the table and column it comes from), to carry
// NOT NULL and foreign keys through views, as PostgREST does.
const viewRules = await q(
  `select v.oid::int as view, r.ev_action::text as tree
     from pg_class v
     join pg_namespace n on n.oid = v.relnamespace
     join pg_rewrite r on r.ev_class = v.oid
    where n.nspname = any($1) and v.relkind in ('v', 'm')`,
  [SCHEMAS],
);
const baseColumnNames = new Map(
  (
    await q(
      `select a.attrelid::int as rel, a.attnum as num, a.attname::text as name
         from pg_attribute a join pg_class c on c.oid = a.attrelid
        where c.relkind in ('r', 'p') and a.attnum > 0 and not a.attisdropped`,
    )
  ).map((row) => [`${row.rel}:${row.num}`, row.name]),
);
const viewSources = [];
for (const rule of viewRules) {
  // Only the outermost target list names the view's columns.
  const targetList = rule.tree.slice(rule.tree.indexOf(":targetList"));
  const entry =
    /\{TARGETENTRY .*?:resname (\S+) :ressortgroupref \d+ :resorigtbl (\d+) :resorigcol (\d+)/g;
  for (const match of targetList.matchAll(entry)) {
    const [, viewColumn, table, column] = match;
    const baseColumn = baseColumnNames.get(`${table}:${column}`);
    if (Number(table) !== 0 && baseColumn) {
      viewSources.push({
        view: rule.view,
        base: Number(table),
        view_column: viewColumn,
        base_column: baseColumn,
      });
    }
  }
}

const functions = await q(
  `select n.nspname as schema, p.proname as name, p.oid::int as oid,
          p.proretset as setof, p.prorettype::int as rettype,
          coalesce(p.proallargtypes, p.proargtypes::oid[])::int[] as argtypes,
          coalesce(p.proargmodes::text[], array_fill('i'::text, array[p.pronargs])) as modes,
          p.proargnames::text[] as argnames, p.pronargdefaults as ndefaults, p.pronargs as nargs
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = any($1) and p.prokind = 'f'
      and p.prorettype <> 'trigger'::regtype and p.prorettype <> 'event_trigger'::regtype
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
    order by p.proname, p.oid`,
  [SCHEMAS],
);

await client.end();

// ---------------------------------------------------------------- types
const ident = (name) =>
  /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name);

function tsType(oid) {
  const type = types.get(oid);
  if (!type) {
    return "unknown";
  }
  if (type.kind === "d") {
    return tsType(type.base);
  }
  if (type.category === "A" && type.elem) {
    return `${tsType(type.elem)}[]`;
  }
  if (type.kind === "e") {
    const e = enumByOid.get(oid);
    return `Database[${JSON.stringify(e.schema)}]["Enums"][${JSON.stringify(e.name)}]`;
  }
  if (type.kind === "c") {
    const rel = relationByOid.get(type.relid);
    if (rel) {
      const group = rel.kind === "v" || rel.kind === "m" ? "Views" : "Tables";
      return `Database[${JSON.stringify(rel.schema)}][${JSON.stringify(group)}][${JSON.stringify(rel.name)}]["Row"]`;
    }
    return "unknown";
  }
  switch (type.name) {
    case "bool":
      return "boolean";
    case "int2":
    case "int4":
    case "int8":
    case "float4":
    case "float8":
    case "numeric":
    case "oid":
      return "number";
    case "json":
    case "jsonb":
      return "Json";
    case "void":
      return "undefined";
    case "inet":
    case "cidr":
      return "unknown";
    case "record":
      return "Record<string, unknown>";
    case "bytea":
    case "text":
    case "varchar":
    case "bpchar":
    case "char":
    case "name":
    case "uuid":
    case "date":
    case "time":
    case "timetz":
    case "timestamp":
    case "timestamptz":
    case "interval":
    case "citext":
    case "tsvector":
      return "string";
    default:
      return "unknown";
  }
}

const columnsByRel = new Map();
for (const column of columns) {
  if (!columnsByRel.has(column.rel)) {
    columnsByRel.set(column.rel, []);
  }
  columnsByRel.get(column.rel).push(column);
}

const notNullViewColumn = new Map();
for (const source of viewSources) {
  const base = (columnsByRel.get(source.base) ?? []).find(
    (column) => column.name === source.base_column,
  );
  const key = `${source.view}:${source.view_column}`;
  const previous = notNullViewColumn.get(key);
  // A column fed by more than one base column is only safe if all are NOT NULL.
  notNullViewColumn.set(key, (previous ?? true) && Boolean(base?.notnull));
}

function relationships(rel) {
  const list = [];
  const push = (fk, columnsOverride) => {
    const target = relationByOid.get(fk.ref);
    // PostgREST embeds only within one schema.
    if (!target || target.schema !== rel.schema) {
      return;
    }
    list.push(
      block([
        `foreignKeyName: ${JSON.stringify(fk.name)}`,
        `columns: ${JSON.stringify(columnsOverride ?? fk.cols)}`,
        `isOneToOne: ${fk.one_to_one}`,
        `referencedRelation: ${JSON.stringify(target.name)}`,
        `referencedColumns: ${JSON.stringify(fk.refcols)}`,
      ]),
    );
  };
  if (rel.kind === "v" || rel.kind === "m") {
    const sources = viewSources.filter((source) => source.view === rel.oid);
    for (const fk of foreignKeys) {
      const mapped = fk.cols.map(
        (col) =>
          sources.find((s) => s.base === fk.rel && s.base_column === col)
            ?.view_column,
      );
      if (mapped.every(Boolean)) {
        push(fk, mapped);
      }
    }
  } else {
    for (const fk of foreignKeys.filter((f) => f.rel === rel.oid)) {
      push(fk);
      // The referenced columns may also be exposed by a view; PostgREST
      // lists that view as a second target for the same foreign key.
      const views = new Set(
        viewSources.filter((v) => v.base === fk.ref).map((v) => v.view),
      );
      for (const view of views) {
        const mapped = fk.refcols.map(
          (col) =>
            viewSources.find(
              (v) =>
                v.view === view && v.base === fk.ref && v.base_column === col,
            )?.view_column,
        );
        if (mapped.every(Boolean)) {
          push({ ...fk, ref: view, refcols: mapped });
        }
      }
    }
  }
  list.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  return list.length ? `[\n${list.join(",\n")}\n]` : "[]";
}

/** An object type Prettier keeps expanded, like the old generator's output. */
function block(entries) {
  return `{\n${entries.join(";\n")}\n}`;
}

/** A NOT NULL json column is typed NonNullable<Json>. */
function columnType(column, isNullable) {
  const type = tsType(column.type);
  return type === "Json" && !isNullable ? "NonNullable<Json>" : type;
}

function relationBlock(rel) {
  const cols = columnsByRel.get(rel.oid) ?? [];
  const isView = rel.kind === "v" || rel.kind === "m";
  const nullable = (column) =>
    isView
      ? !notNullViewColumn.get(`${rel.oid}:${column.name}`)
      : !column.notnull;
  const row = cols.map(
    (c) =>
      `${ident(c.name)}: ${columnType(c, nullable(c))}${nullable(c) && tsType(c.type) !== "unknown" ? " | null" : ""}`,
  );
  const insert = cols.map((c) => {
    if (c.generated === "s" || c.identity === "a") {
      return `${ident(c.name)}?: never`;
    }
    const optional = nullable(c) || c.hasdef || c.identity === "d";
    return `${ident(c.name)}${optional ? "?" : ""}: ${columnType(c, nullable(c))}${nullable(c) && tsType(c.type) !== "unknown" ? " | null" : ""}`;
  });
  const update = cols.map((c) =>
    c.generated === "s" || c.identity === "a"
      ? `${ident(c.name)}?: never`
      : `${ident(c.name)}?: ${columnType(c, nullable(c))}${nullable(c) && tsType(c.type) !== "unknown" ? " | null" : ""}`,
  );
  if (isView) {
    return `${ident(rel.name)}: ${block([`Row: ${block(row)}`, "ComputedFields: never", `Relationships: ${relationships(rel)}`])}`;
  }
  return `${ident(rel.name)}: ${block([`Row: ${block(row)}`, "ComputedFields: never", `Insert: ${block(insert)}`, `Update: ${block(update)}`, `Relationships: ${relationships(rel)}`])}`;
}

/** A table row argument excludes computed fields, as PostgREST expects. */
function argType(oid) {
  const type = tsType(oid);
  const match = /^(Database\[[^\]]+\]\[[^\]]+\]\[[^\]]+\])\["Row"\]$/.exec(
    type,
  );
  return match ? `Omit<${type}, ${match[1]}["ComputedFields"]>` : type;
}

function functionBlock(fn) {
  const names = fn.argnames ?? [];
  const inArgs = [];
  const outCols = [];
  fn.argtypes.forEach((type, index) => {
    const mode = fn.modes[index];
    const name = names[index] ?? "";
    if (mode === "i" || mode === "b" || mode === "v") {
      inArgs.push({ name, type });
    }
    if (mode === "o" || mode === "b" || mode === "t") {
      outCols.push({ name, type });
    }
  });
  const firstDefault = inArgs.length - fn.ndefaults;
  const args =
    inArgs.length === 0
      ? "Record<PropertyKey, never>"
      : `{ ${inArgs
          .map((arg, index) => ({ ...arg, optional: index >= firstDefault }))
          .sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0))
          .map(
            (arg) =>
              `${ident(arg.name)}${arg.optional ? "?" : ""}: ${argType(arg.type)}`,
          )
          .join("; ")} }`;

  let returns;
  let setofOptions = "";
  const rettype = types.get(fn.rettype);
  if (outCols.length > 0) {
    returns = `{ ${[...outCols]
      .sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0))
      .map((col) => `${ident(col.name)}: ${tsType(col.type)}`)
      .join("; ")} }`;
    if (fn.setof) {
      returns += "[]";
    }
  } else {
    returns = tsType(fn.rettype);
    const rel = rettype?.kind === "c" ? relationByOid.get(rettype.relid) : null;
    if (rel) {
      setofOptions = ` SetofOptions: { from: "*"; to: ${JSON.stringify(rel.name)}; isOneToOne: ${!fn.setof}; isSetofReturn: ${fn.setof} };`;
    }
    if (fn.setof) {
      returns += "[]";
    }
  }
  return `{ Args: ${args}; Returns: ${returns};${setofOptions} }`;
}

function schemaBlock(schema) {
  const tables = relations.filter(
    (r) => r.schema === schema && (r.kind === "r" || r.kind === "p"),
  );
  const views = relations.filter(
    (r) => r.schema === schema && (r.kind === "v" || r.kind === "m"),
  );
  const fns = functions.filter((f) => f.schema === schema);
  const byName = new Map();
  for (const fn of fns) {
    if (!byName.has(fn.name)) {
      byName.set(fn.name, []);
    }
    byName.get(fn.name).push(functionBlock(fn));
  }
  const fnEntries = [...byName.entries()].map(
    ([name, blocks]) =>
      `${ident(name)}: ${blocks.length === 1 ? blocks[0] : blocks.join(" | ")}`,
  );
  const schemaEnums = enums.filter((e) => e.schema === schema);
  const empty = block(["[_ in never]: never"]);
  return `${schema}: {
    Tables: ${tables.length ? block(tables.map(relationBlock)) : empty};
    Views: ${views.length ? block(views.map(relationBlock)) : empty};
    Functions: ${fnEntries.length ? block(fnEntries) : empty};
    Enums: ${schemaEnums.length ? block(schemaEnums.map((e) => `${ident(e.name)}: ${e.labels.map((l) => JSON.stringify(l)).join(" | ")}`)) : empty};
    CompositeTypes: ${empty};
  }`;
}

const helpers = `
type DatabaseWithoutInternals = Database;

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">];

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends { Row: infer R }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends { Row: infer R }
      ? R
      : never
    : never;

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"] | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends { Insert: infer I }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends { Insert: infer I }
      ? I
      : never
    : never;

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"] | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends { Update: infer U }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends { Update: infer U }
      ? U
      : never
    : never;

export type Enums<
  DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"] | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never;

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"] | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never;
`;

const constants = `export const Constants = {
${SCHEMAS.map(
  (schema) =>
    `  ${schema}: { Enums: { ${enums
      .filter((e) => e.schema === schema)
      .map(
        (e) =>
          `${ident(e.name)}: [${e.labels.map((l) => JSON.stringify(l)).join(", ")}]`,
      )
      .join(", ")} } },`,
).join("\n")}
} as const;
`;

const source = `// Generated by scripts/gen-db-types.mjs from the Neon database. Do not edit.
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

export type Database = {
  ${SCHEMAS.map(schemaBlock).join(";\n  ")};
};
${helpers}
${constants}`;

writeFileSync(OUT, source);
execFileSync(
  "pnpm",
  ["exec", "prettier", "--write", "src/lib/db/database.types.ts"],
  {
    stdio: "inherit",
    shell: true,
  },
);
console.log(`Wrote ${OUT}`);
