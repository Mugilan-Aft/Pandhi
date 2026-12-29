begin;

select no_plan();

create function pg_temp.stock_idempotency_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  dosa_item uuid := '11111111-1111-4111-8111-11111111aa03';
  dosa_variant uuid := '11111111-1111-4111-8111-11111111aa04';
  milk_item uuid := '11111111-1111-4111-8111-11111111f301';
  grounds_item uuid := '11111111-1111-4111-8111-11111111f303';
  till_id uuid;
  table_h1 uuid;
  table_h2 uuid;
  recipe_id uuid;
  bill_a uuid;
  bill_b uuid;
  line_b uuid;
  placed jsonb;
  initial_milk numeric;
  initial_grounds numeric;
  after_settle_milk numeric;
  after_settle_grounds numeric;
  after_order_milk numeric;
  lines jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 2
    )
  );
begin
  select id into till_id
  from public.terminals
  where restaurant_id = restaurant
  limit 1;

  select id into table_h1
  from public.dining_tables
  where qr_token = 'harbour-table-1';

  select id into table_h2
  from public.dining_tables
  where qr_token = 'harbour-table-2';

  insert into public.recipes (restaurant_id, menu_item_id)
  values (restaurant, dosa_item)
  returning id into recipe_id;

  insert into public.recipe_lines (restaurant_id, recipe_id, item_id, qty_base, wastage_bp)
  values (restaurant, recipe_id, milk_item, 50, 0);

  insert into public.recipe_outputs (restaurant_id, recipe_id, item_id, qty_base)
  values (restaurant, recipe_id, grounds_item, 5);

  select coalesce(sum(qty), 0) into initial_milk
  from public.stock_movements
  where item_id = milk_item;

  select coalesce(sum(qty), 0) into initial_grounds
  from public.stock_movements
  where item_id = grounds_item;

  update public.restaurants
  set stock_deduct_on = 'settle'
  where id = restaurant;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';

  perform app.open_shift(till_id, 0);
  placed := app.place_order(table_h1, 'dine_in', lines, null, till_id, '{}'::uuid[]);
  bill_a := (placed->>'id')::uuid;

  execute 'reset role';

  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = milk_item),
    initial_milk,
    'placing an order when stock_deduct_on = settle does not deduct stock yet'
  );

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';

  perform app.settle_bill(
    bill_a,
    jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', (placed->>'total_paise')::bigint))
  );

  execute 'reset role';

  select coalesce(sum(qty), 0) into after_settle_milk
  from public.stock_movements
  where item_id = milk_item;

  select coalesce(sum(qty), 0) into after_settle_grounds
  from public.stock_movements
  where item_id = grounds_item;

  return next is(
    after_settle_milk,
    initial_milk - 100,
    'settling a bill deducts recipe ingredients once (2 * 50 = 100)'
  );
  return next is(
    after_settle_grounds,
    initial_grounds + 10,
    'settling a bill posts recipe byproducts once (2 * 5 = 10)'
  );

  -- Replaying post_bill_stock must be strictly idempotent.
  perform app.post_bill_stock(bill_a);
  perform app.post_bill_stock(bill_a);

  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = milk_item),
    after_settle_milk,
    'replaying post_bill_stock does not double-deduct ingredients'
  );
  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = grounds_item),
    after_settle_grounds,
    'replaying post_bill_stock does not double-credit byproducts'
  );
  return next is(
    (
      select count(*)::bigint
      from public.stock_movements as m
      join public.bill_lines as l on l.id = m.bill_line_id
      where l.bill_id = bill_a
        and m.movement_type in ('sale', 'byproduct')
    ),
    2::bigint,
    'exactly one sale and one byproduct movement row exist per bill line'
  );

  -- Voiding reverses stock once, and replaying reverse_bill_stock is idempotent.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';

  perform app.void_bill(bill_a, 'other', 'Stock idempotency void check', null);

  execute 'reset role';

  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = milk_item),
    initial_milk,
    'voiding a settled bill reverses ingredient deductions back to initial balance'
  );
  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = grounds_item),
    initial_grounds,
    'voiding a settled bill reverses byproduct credits back to initial balance'
  );

  perform app.reverse_bill_stock(bill_a, 'void');
  perform app.reverse_bill_stock(bill_a, 'void');

  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = milk_item),
    initial_milk,
    'replaying reverse_bill_stock does not double-credit stock'
  );

  -- Verify stock_deduct_on = kot deducts when KOT is fired and stays idempotent on replay and settle.
  update public.restaurants
  set stock_deduct_on = 'kot'
  where id = restaurant;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';

  placed := app.place_order(table_h2, 'dine_in', lines, null, till_id, '{}'::uuid[]);
  bill_b := (placed->>'id')::uuid;

  execute 'reset role';

  select coalesce(sum(qty), 0) into after_order_milk
  from public.stock_movements
  where item_id = milk_item;

  return next is(
    after_order_milk,
    initial_milk - 100,
    'placing an order when stock_deduct_on = kot deducts immediately on KOT creation'
  );

  select id into line_b
  from public.bill_lines
  where bill_id = bill_b
    and kind = 'item'
  limit 1;

  perform app.post_line_stock(line_b, 'kot');
  perform app.post_line_stock(line_b, 'kot');

  return next is(
    (select coalesce(sum(qty), 0) from public.stock_movements where item_id = milk_item),
    after_order_milk,
    'replaying post_line_stock(kot) does not double-deduct stock'
  );
end;
$$;

select * from pg_temp.stock_idempotency_checks();

select * from finish();

rollback;
