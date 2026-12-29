begin;

select no_plan();

create function pg_temp.billing_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  kitchen uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4';
  captain uuid := 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  addon uuid := '11111111-1111-4111-8111-11111111aa06';
  item uuid := '11111111-1111-4111-8111-11111111aa03';
  price_list uuid := '11111111-1111-4111-8111-11111111aa07';
  staff_meal uuid := '11111111-1111-4111-8111-11111111aa0e';
  settled_seed uuid := '11111111-1111-4111-8111-11111111d001';
  actor uuid;
  table_id uuid;
  till_id uuid;
  second_till uuid := '11111111-1111-4111-8111-11111111e001';
  preview jsonb;
  placed jsonb;
  added jsonb;
  placed_bill uuid;
  open_bill uuid;
  mismatch_bill uuid;
  stored_total bigint;
  stored_price bigint;
  second_price bigint;
  paid bigint;
  affected bigint;
  deleted bigint;
  outcome text;
  fy text;
  tampered jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', jsonb_build_array('11111111-1111-4111-8111-11111111aa06'),
      'qty', 1,
      'unit_price', 1,
      'line_total', 1,
      'total', 1
    )
  );
  plain jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', jsonb_build_array('11111111-1111-4111-8111-11111111aa06'),
      'qty', 1
    )
  );
begin
  return next is(
    app.financial_year('2026-03-31 18:29:00+00', 'Asia/Kolkata'),
    '2025-26',
    '31 March 23:59 IST is the previous financial year'
  );
  return next is(
    app.financial_year('2026-03-31 18:30:00+00', 'Asia/Kolkata'),
    '2026-27',
    '1 April 00:00 IST starts the new financial year'
  );
  return next is(
    app.allocate_bill_no(restaurant, null, '2026-03-31 18:29:00+00'),
    'HC/2025-26/000001',
    'the first bill of a financial year is 000001'
  );
  return next is(
    app.allocate_bill_no(restaurant, null, '2026-03-31 18:29:00+00'),
    'HC/2025-26/000002',
    'bill numbers in one financial year have no gaps'
  );

  select id into till_id
  from public.terminals
  where restaurant_id = restaurant
  limit 1;
  insert into public.terminals (id, restaurant_id, name)
  values (second_till, restaurant, 'Second till');
  update public.restaurants
  set bill_series = 'terminal'
  where id = restaurant;
  fy := app.financial_year(pg_catalog.now(), 'Asia/Kolkata');
  return next is(
    app.allocate_bill_no(restaurant, till_id, pg_catalog.now()),
    'HC/' || fy || '/000001',
    'each terminal has its own bill series'
  );
  return next is(
    app.allocate_bill_no(restaurant, second_till, pg_catalog.now()),
    'HC/' || fy || '/000001',
    'a second terminal starts its own series at 000001'
  );
  return next is(
    app.allocate_bill_no(restaurant, till_id, pg_catalog.now()),
    'HC/' || fy || '/000002',
    'a terminal series stays gapless on its own'
  );
  update public.restaurants
  set bill_series = 'restaurant'
  where id = restaurant;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(tampered, 'dine_in', '{}'::uuid[]);
  execute 'reset role';
  return next is(
    (preview->>'total_paise')::bigint,
    14000::bigint,
    'a tampered preview still uses the dine-in price list'
  );

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(plain, 'dine_in', '{}'::uuid[]);
  execute 'reset role';
  return next is(
    (preview->>'total_paise')::bigint,
    14000::bigint,
    'the same items without a fake price quote the same total'
  );

  select id into table_id
  from public.dining_tables
  where restaurant_id = restaurant
  limit 1;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_id, 'dine_in', tampered, null, null, '{}'::uuid[]);
  execute 'reset role';
  placed_bill := (placed->>'id')::uuid;
  return next is((placed->>'total_paise')::bigint, 14000::bigint, 'place_order ignores a payload total');
  return next matches(
    placed->>'bill_no',
    '^HC/[0-9]{4}-[0-9]{2}/[0-9]{6}$',
    'bill numbers use prefix, financial year, and six digits'
  );

  select unit_price_paise into stored_price
  from public.bill_lines
  where bill_id = placed_bill
    and kind = 'item';
  return next is(stored_price, 12000::bigint, 'the stored unit price is the price-list price');

  update public.price_list_items
  set price_paise = 1000
  where price_list_id = price_list
    and variant_id = variant;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  added := app.add_items(
    placed_bill,
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1, 'unit_price', 1))
  );
  execute 'reset role';
  return next is((added->>'total_paise')::bigint, 15000::bigint, 'a later menu price applies only to the new line');

  select unit_price_paise into stored_price
  from public.bill_lines
  where bill_id = placed_bill
    and kind = 'item'
  order by sort_order
  limit 1;
  select unit_price_paise into second_price
  from public.bill_lines
  where bill_id = placed_bill
    and kind = 'item'
  order by sort_order desc
  limit 1;
  return next is(stored_price, 12000::bigint, 'the original line keeps its snapshotted price');
  return next is(second_price, 1000::bigint, 'the added line uses the price list at the time it was added');

  update public.price_list_items
  set price_paise = 12000
  where price_list_id = price_list
    and variant_id = variant;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.open_shift(till_id, 0);
  perform app.settle_bill(
    placed_bill,
    jsonb_build_array(
      jsonb_build_object('method', 'cash', 'amount_paise', 10000, 'total', 1),
      jsonb_build_object(
        'method', 'upi',
        'amount_paise', 5000,
        'reference', 'UPI-1',
        'utr_last4', '1234',
        'channel_id', '11111111-1111-4111-8111-11111111c0a1'
      )
    )
  );
  execute 'reset role';
  select total_paise, status into stored_total, outcome
  from public.bills
  where id = placed_bill;
  return next is(stored_total, 15000::bigint, 'settlement keeps the server total');
  return next is(outcome, 'settled', 'a split payment that matches the total settles the bill');
  select coalesce(sum(amount_paise), 0) into paid
  from public.payments
  where bill_id = placed_bill;
  return next is(paid, stored_total, 'captured payments sum to the bill total');

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    perform app.settle_bill(
      placed_bill,
      jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', 15000))
    );
    execute 'reset role';
    return next ok(false, 'a settled bill was settled again');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '42501', 'a settled bill cannot be settled again');
  end;

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    perform app.add_items(
      placed_bill,
      jsonb_build_array(jsonb_build_object('variant_id', variant, 'qty', 1))
    );
    execute 'reset role';
    return next ok(false, 'items were added to a settled bill');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '42501', 'items cannot be added to a settled bill');
  end;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  perform app.return_bill(placed_bill, 'quality', 'Guest refused the dish', null);
  execute 'reset role';
  select total_paise, status into stored_total, outcome
  from public.bills
  where id = placed_bill;
  return next is(outcome, 'settled', 'return leaves the settled bill unchanged');
  return next is(stored_total, 15000::bigint, 'return does not rewrite the total');
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = placed_bill
        and action = 'returned'
        and reason = 'Guest refused the dish'
        and before->>'total_paise' = '15000'
        and after->>'total_paise' = '15000'
    ),
    'return writes an event with the reason and both totals'
  );

  foreach actor in array array[owner, manager, cashier, kitchen]
  loop
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', actor, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', actor::text, true);
    execute 'set local role authenticated';
    update public.bills
    set total_paise = 1
    where id = placed_bill;
    get diagnostics affected = row_count;
    execute 'reset role';
    return next is(affected, 0::bigint, 'no role can update a closed bill');
  end loop;
  execute 'reset role';
  select total_paise into stored_total from public.bills where id = placed_bill;
  return next is(stored_total, 15000::bigint, 'the closed total is unchanged after direct updates');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  delete from public.bills where id = placed_bill;
  get diagnostics affected = row_count;
  delete from public.bill_lines where bill_id = placed_bill;
  get diagnostics deleted = row_count;
  execute 'reset role';
  return next is(affected + deleted, 0::bigint, 'no role can delete a closed bill or its lines');
  return next ok(
    exists (select 1 from public.bills where id = placed_bill and status = 'settled'),
    'the closed bill still exists'
  );

  begin
    execute 'set local row_security = off';
    update public.bills set total_paise = 1 where id = settled_seed;
    return next ok(false, 'bypassing row security edited a settled bill');
  exception
    when others then
      return next is(sqlstate, '42501', 'a settled bill stays immutable even if row security is off');
  end;
  execute 'set local row_security = on';
  select total_paise into stored_total from public.bills where id = settled_seed;
  return next is(stored_total, 0::bigint, 'the seeded settled total was not rewritten');

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, business_date, created_by
    )
    values (restaurant, 'PROBE-OWN', '2026-27', 'dine_in', '2026-11-24', cashier);
    execute 'reset role';
    return next ok(false, 'a cashier inserted a bill directly');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '42501', 'a cashier cannot insert a bill directly');
  end;

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', kitchen, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', kitchen::text, true);
    execute 'set local role authenticated';
    perform app.place_order(table_id, 'dine_in', plain, null, null, '{}'::uuid[]);
    execute 'reset role';
    return next ok(false, 'kitchen placed an order');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '42501', 'kitchen cannot place an order');
  end;

  insert into public.staff (restaurant_id, user_id, role, active)
  values (restaurant, captain, 'captain', true);
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_id, 'dine_in', plain, null, null, '{}'::uuid[]);
  execute 'reset role';
  open_bill := (placed->>'id')::uuid;

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', captain, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', captain::text, true);
    execute 'set local role authenticated';
    perform app.settle_bill(
      open_bill,
      jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', 14000))
    );
    execute 'reset role';
    return next ok(false, 'a captain settled a bill');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '42501', 'a captain cannot settle a bill');
  end;

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    perform app.void_bill(open_bill, 'wrong_table', '   ', null);
    execute 'reset role';
    return next ok(false, 'a blank reason voided a bill');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '23514', 'void requires a reason');
  end;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  perform app.void_bill(open_bill, 'wrong_table', 'Wrong table', null);
  execute 'reset role';
  select status, total_paise into outcome, stored_total
  from public.bills
  where id = open_bill;
  return next is(outcome, 'void', 'void records a new status');
  return next is(stored_total, 14000::bigint, 'void does not rewrite the total');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_id, 'dine_in', plain, null, null, '{}'::uuid[]);
  begin
    perform app.settle_bill(
      (placed->>'id')::uuid,
      jsonb_build_array(
        jsonb_build_object('method', 'cash', 'amount_paise', 4000),
        jsonb_build_object('method', 'card', 'amount_paise', 4000)
      )
    );
    execute 'reset role';
    return next ok(false, 'a short payment settled a bill');
  exception
    when others then
      mismatch_bill := (placed->>'id')::uuid;
      execute 'reset role';
      return next is(sqlstate, '23514', 'payments must equal the bill total');
  end;
  select status into outcome from public.bills where id = mismatch_bill;
  return next is(outcome, 'open', 'a rejected payment leaves the bill open');
  return next is(
    (select count(*) from public.payments where bill_id = mismatch_bill),
    0::bigint,
    'a rejected payment is not stored'
  );

  update public.menu_items
  set tax_rate_bp = 500, tax_inclusive = false
  where id = item;
  update public.price_list_items
  set price_paise = 10000
  where price_list_id = price_list
    and variant_id = variant;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->>'subtotal_paise')::bigint, 10000::bigint, 'exclusive tax keeps the list price as the subtotal');
  return next is((preview->'tax_breakup'->>'cgst_paise')::bigint, 250::bigint, 'CGST is half of a 5% exclusive tax');
  return next is((preview->'tax_breakup'->>'sgst_paise')::bigint, 250::bigint, 'SGST is half of a 5% exclusive tax');
  return next is((preview->>'total_paise')::bigint, 10500::bigint, 'exclusive tax is added to the list price');

  update public.menu_items
  set tax_inclusive = true
  where id = item;
  update public.price_list_items
  set price_paise = 10500
  where price_list_id = price_list
    and variant_id = variant;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->>'subtotal_paise')::bigint, 10000::bigint, 'inclusive tax backs the taxable value out of the list price');
  return next is((preview->'tax_breakup'->>'cgst_paise')::bigint, 250::bigint, 'inclusive CGST matches the exclusive fixture');
  return next is((preview->>'total_paise')::bigint, 10500::bigint, 'inclusive pricing does not add tax on top');

  update public.menu_items
  set tax_rate_bp = 0, tax_inclusive = false
  where id = item;
  update public.price_list_items
  set price_paise = 10050
  where price_list_id = price_list
    and variant_id = variant;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->>'round_off_paise')::bigint, 50::bigint, '50 paise rounds up to the next rupee');
  return next is((preview->>'total_paise')::bigint, 10100::bigint, 'half-up round-off is part of the payable total');

  update public.price_list_items
  set price_paise = 10010
  where price_list_id = price_list
    and variant_id = variant;
  update public.menu_items
  set tax_rate_bp = 500
  where id = item;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->'tax_breakup'->>'cgst_paise')::bigint, 250::bigint, 'an odd tax paisa leaves CGST rounded down');
  return next is((preview->'tax_breakup'->>'sgst_paise')::bigint, 251::bigint, 'the odd tax paisa is added to SGST');
  return next is((preview->>'round_off_paise')::bigint, -11::bigint, 'a remainder under 50 paise rounds down');

  update public.restaurants
  set gst_mode = 'igst'
  where id = restaurant;
  update public.price_list_items
  set price_paise = 10000
  where price_list_id = price_list
    and variant_id = variant;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->'tax_breakup'->>'igst_paise')::bigint, 500::bigint, 'IGST mode puts the whole tax in IGST');
  return next is((preview->'tax_breakup'->>'cgst_paise')::bigint, 0::bigint, 'IGST mode does not also charge CGST');

  update public.restaurants
  set gst_mode = 'cgst_sgst', service_charge_bp = 1000, packaging_charge_paise = 500
  where id = restaurant;
  update public.menu_items
  set tax_rate_bp = 0
  where id = item;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    '{}'::uuid[]
  );
  execute 'reset role';
  return next is((preview->'tax_breakup'->>'service_paise')::bigint, 1000::bigint, 'service charge is the restaurant rate, not a caller amount');
  return next is((preview->'tax_breakup'->>'packaging_paise')::bigint, 500::bigint, 'packaging charge is the restaurant amount');
  return next is((preview->>'total_paise')::bigint, 11500::bigint, 'service and packaging are included before round-off');
  return next ok(
    exists (
      select 1
      from jsonb_array_elements(preview->'lines') as line
      where line->>'kind' = 'round_off'
    ),
    'round-off is its own line'
  );

  update public.restaurants
  set service_charge_bp = 0, packaging_charge_paise = 0
  where id = restaurant;
  update public.price_list_items
  set price_paise = 100000
  where price_list_id = price_list
    and variant_id = variant;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    array[staff_meal]
  );
  execute 'reset role';
  return next is((preview->>'discount_paise')::bigint, 5000::bigint, 'a cashier discount stops at the role cap');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  preview := app.preview_bill(
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)),
    'dine_in',
    array[staff_meal]
  );
  execute 'reset role';
  return next is((preview->>'discount_paise')::bigint, 10000::bigint, 'an owner discount uses the rule, not a caller amount');
  return next is((preview->>'total_paise')::bigint, 90000::bigint, 'the payable total is subtotal minus the server discount');
end;
$$;

select * from pg_temp.billing_checks();

select * from finish();

rollback;
