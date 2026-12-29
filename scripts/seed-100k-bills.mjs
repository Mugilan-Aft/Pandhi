/** DEV ONLY — never run against the production Neon branch the till uses. */
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

import pg from "pg";

const { Client } = pg;

const DEFAULT_RESTAURANT_ID = "11111111-1111-4111-8111-111111111111";
const DEFAULT_ACTOR_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const DEFAULT_MENU_ITEM_ID = "11111111-1111-4111-8111-11111111aa03";
const DEFAULT_VARIANT_ID = "11111111-1111-4111-8111-11111111aa04";
const DEFAULT_CATEGORY_ID = "11111111-1111-4111-8111-11111111aa02";

function parseDotEnv() {
  const path = resolve(process.cwd(), ".env");
  if (!existsSync(path)) {
    return {};
  }
  const result = {};
  for (const line of readFileSync(path, "utf8").split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) {
      continue;
    }
    const idx = trimmed.indexOf("=");
    if (idx > 0) {
      result[trimmed.slice(0, idx)] = trimmed.slice(idx + 1);
    }
  }
  return result;
}

function parseArgs(argv) {
  const options = {
    count: 100_000,
    prefix: "PERF",
    restaurantId: DEFAULT_RESTAURANT_ID,
    benchmark: false,
    cleanup: false,
    dbUrl: null,
  };
  for (const arg of argv) {
    if (arg === "--benchmark") {
      options.benchmark = true;
    } else if (arg === "--cleanup") {
      options.cleanup = true;
    } else if (arg.startsWith("--count=")) {
      const value = Number(arg.slice("--count=".length));
      if (!Number.isInteger(value) || value < 1) {
        throw new Error("--count must be a positive integer");
      }
      options.count = value;
    } else if (arg.startsWith("--prefix=")) {
      options.prefix = arg.slice("--prefix=".length).trim() || "PERF";
    } else if (arg.startsWith("--restaurant-id=")) {
      options.restaurantId = arg.slice("--restaurant-id=".length).trim();
    } else if (arg.startsWith("--db-url=")) {
      options.dbUrl = arg.slice("--db-url=".length).trim();
    } else if (arg === "--help" || arg === "-h") {
      console.log(
        "Usage: node scripts/seed-100k-bills.mjs [--count=100000] [--prefix=PERF] [--benchmark] [--cleanup] [--db-url=postgres://...]",
      );
      process.exit(0);
    }
  }
  return options;
}

function resolveDbUrl(explicit) {
  if (explicit) {
    return explicit;
  }
  const fileEnv = parseDotEnv();
  return (
    process.env.DATABASE_URL ||
    process.env.DB_DIRECT_URL ||
    fileEnv.DB_DIRECT_URL ||
    fileEnv.SESSION_POOLER ||
    "postgresql://postgres:postgres@127.0.0.1:54322/postgres"
  );
}

async function cleanupBills(client, restaurantId, prefix) {
  const likePattern = `${prefix}/%`;
  await client.query("begin");
  try {
    await client.query("select set_config('app.bill_write', 'on', true)");
    await client.query(
      `delete from public.payments
       where restaurant_id = $1
         and bill_id in (
           select id from public.bills
           where restaurant_id = $1 and bill_no like $2
         )`,
      [restaurantId, likePattern],
    );
    await client.query(
      `delete from public.bill_lines
       where restaurant_id = $1
         and bill_id in (
           select id from public.bills
           where restaurant_id = $1 and bill_no like $2
         )`,
      [restaurantId, likePattern],
    );
    const deleted = await client.query(
      `delete from public.bills
       where restaurant_id = $1 and bill_no like $2`,
      [restaurantId, likePattern],
    );
    await client.query("commit");
    console.log(`Cleaned up ${deleted.rowCount ?? 0} ${prefix} bills.`);
  } catch (error) {
    await client.query("rollback");
    throw error;
  }
}

async function seedBills(client, options) {
  const { count, prefix, restaurantId } = options;
  const terminalRes = await client.query(
    `select id from public.terminals where restaurant_id = $1 order by created_at limit 1`,
    [restaurantId],
  );
  const terminalId = terminalRes.rows[0]?.id ?? null;

  const actorRes = await client.query(
    `select user_id from public.staff where restaurant_id = $1 and active = true order by created_at limit 1`,
    [restaurantId],
  );
  const actorId = actorRes.rows[0]?.user_id ?? DEFAULT_ACTOR_ID;

  const variantRes = await client.query(
    `select v.id as variant_id, i.id as item_id, i.category_id
     from public.menu_item_variants as v
     join public.menu_items as i on i.id = v.item_id
     where v.restaurant_id = $1
     order by v.created_at
     limit 1`,
    [restaurantId],
  );
  const variantId = variantRes.rows[0]?.variant_id ?? DEFAULT_VARIANT_ID;
  const menuItemId = variantRes.rows[0]?.item_id ?? DEFAULT_MENU_ITEM_ID;
  const categoryId = variantRes.rows[0]?.category_id ?? DEFAULT_CATEGORY_ID;

  const channelRes = await client.query(
    `select id from public.payment_channels where restaurant_id = $1 and enabled = true order by created_at limit 1`,
    [restaurantId],
  );
  const channelId = channelRes.rows[0]?.id ?? null;

  const maxSeqRes = await client.query(
    `select coalesce(max(nullif(split_part(bill_no, '/', 3), '')::bigint), 0) as max_seq
     from public.bills
     where restaurant_id = $1 and bill_no like $2`,
    [restaurantId, `${prefix}/2026-27/%`],
  );
  const offset = Number(maxSeqRes.rows[0]?.max_seq ?? 0);

  const batchSize = 20_000;
  const startedAt = Date.now();
  let inserted = 0;

  while (inserted < count) {
    const fromSeq = offset + inserted + 1;
    const batchCount = Math.min(batchSize, count - inserted);
    const toSeq = fromSeq + batchCount - 1;

    await client.query("begin");
    try {
      await client.query("select set_config('app.bill_write', 'on', true)");
      await client.query(
        `with seq as (
           select
             s as n,
             gen_random_uuid() as bill_id,
             ($6::date - ((s % 365)::integer)) as b_date,
             case (s % 3)
               when 0 then 'dine_in'::public.order_type
               when 1 then 'takeaway'::public.order_type
               else 'delivery'::public.order_type
             end as o_type,
             case (s % 4)
               when 0 then 'cash'::public.payment_method
               when 1 then (case when $11::uuid is not null then 'upi'::public.payment_method else 'cash'::public.payment_method end)
               when 2 then 'card'::public.payment_method
               else 'cash'::public.payment_method
             end as p_method
           from generate_series($1::bigint, $2::bigint) as s
         ),
         inserted_bills as (
           insert into public.bills (
             id, restaurant_id, bill_no, fy, order_type, status,
             subtotal_paise, discount_paise, tax_breakup, round_off_paise,
             total_paise, terminal_id, business_date, created_by, settled_by,
             created_at, updated_at
           )
           select
             seq.bill_id,
             $3::uuid,
             $4 || '/2026-27/' || lpad(seq.n::text, 7, '0'),
             '2026-27',
             seq.o_type,
             'settled'::public.bill_status,
             12000,
             0,
             '{"taxable_paise":12000,"cgst_paise":300,"sgst_paise":300,"igst_paise":0,"service_paise":0,"packaging_paise":0}'::jsonb,
             0,
             12600,
             $5::uuid,
             seq.b_date,
             $7::uuid,
             $7::uuid,
             (seq.b_date::timestamp + ((seq.n % 43200) || ' seconds')::interval) at time zone 'Asia/Kolkata',
             (seq.b_date::timestamp + ((seq.n % 43200) || ' seconds')::interval) at time zone 'Asia/Kolkata'
           from seq
           returning id
         ),
         inserted_lines as (
           insert into public.bill_lines (
             restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
             item_name, variant_name, qty, unit_price_paise, tax_rate_bp,
             tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order
           )
           select
             $3::uuid,
             seq.bill_id,
             'item'::public.bill_line_kind,
             $8::uuid,
             $9::uuid,
             $10::uuid,
             'Masala dosa',
             'Regular',
             1,
             12000,
             500,
             false,
             0,
             600,
             12600,
             1
           from seq
         )
         insert into public.payments (
           restaurant_id, bill_id, amount_paise, method, status, channel_id, utr_last4, confirmed_by, created_at
         )
         select
           $3::uuid,
           seq.bill_id,
           12600,
           seq.p_method,
           'captured'::public.payment_status,
           case when seq.p_method = 'upi'::public.payment_method then $11::uuid else null end,
           case when seq.p_method = 'upi'::public.payment_method then '1234' else null end,
           case when seq.p_method = 'upi'::public.payment_method then $7::uuid else null end,
           (seq.b_date::timestamp + ((seq.n % 43200) || ' seconds')::interval) at time zone 'Asia/Kolkata'
         from seq`,
        [
          fromSeq,
          toSeq,
          restaurantId,
          prefix,
          terminalId,
          "2026-11-25",
          actorId,
          menuItemId,
          variantId,
          categoryId,
          channelId,
        ],
      );
      await client.query("commit");
    } catch (error) {
      await client.query("rollback");
      throw error;
    }

    inserted += batchCount;
    console.log(`Inserted ${inserted}/${count} bills...`);
  }

  const elapsedMs = Date.now() - startedAt;
  console.log(
    `Seeded ${count} bills (with lines and payments) in ${(elapsedMs / 1000).toFixed(2)}s.`,
  );
}

async function runBenchmarks(client, restaurantId) {
  await client.query(
    "analyze public.bills, public.bill_lines, public.payments",
  );

  const queries = [
    {
      name: "settled_bills_30d_summary",
      sql: `explain analyze
        select count(*), coalesce(sum(total_paise), 0)
        from public.bills
        where restaurant_id = $1
          and status = 'settled'
          and business_date between '2026-10-26' and '2026-11-25'`,
      params: [restaurantId],
    },
    {
      name: "settled_bills_payment_mix_30d",
      sql: `explain analyze
        select p.method, count(*), coalesce(sum(p.amount_paise), 0)
        from public.bills as b
        join public.payments as p on p.bill_id = b.id and p.status = 'captured'
        where b.restaurant_id = $1
          and b.status = 'settled'
          and b.business_date between '2026-10-26' and '2026-11-25'
        group by p.method`,
      params: [restaurantId],
    },
    {
      name: "bills_recent_page_50",
      sql: `explain analyze
        select id, bill_no, business_date, total_paise
        from public.bills
        where restaurant_id = $1
          and status = 'settled'
          and business_date between '2026-11-01' and '2026-11-25'
        order by business_date desc, created_at desc
        limit 50`,
      params: [restaurantId],
    },
  ];

  for (const query of queries) {
    const res = await client.query(query.sql, query.params);
    const planLines = res.rows.map((row) => row["QUERY PLAN"]);
    const execLine = planLines.find((line) =>
      line.startsWith("Execution Time:"),
    );
    console.log(`[bench] ${query.name}: ${execLine ?? planLines.join(" | ")}`);
  }
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  const dbUrl = resolveDbUrl(options.dbUrl);
  const client = new Client({ connectionString: dbUrl });
  await client.connect();
  try {
    if (options.cleanup) {
      await cleanupBills(client, options.restaurantId, options.prefix);
      return;
    }
    await seedBills(client, options);
    if (options.benchmark) {
      await runBenchmarks(client, options.restaurantId);
    }
  } finally {
    await client.end();
  }
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
