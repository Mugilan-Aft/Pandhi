begin;

select no_plan();

create function pg_temp.act_as(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
end;
$$;

-- The unit prices on a bill, in the order they were added.
create function pg_temp.prices(p_bill uuid)
returns bigint[]
language sql
security definer
as $$
  select array_agg(unit_price_paise order by sort_order)
  from public.bill_lines
  where bill_id = p_bill and kind = 'item'
$$;

create function pg_temp.dish_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  ac_room uuid := '11111111-1111-4111-8111-1111111111f1';
  kitchen uuid := (
    select id from public.stations
    where restaurant_id = '11111111-1111-4111-8111-111111111111'
    order by name limit 1
  );
  yard uuid;
  na uuid;
  na2 uuid;
  h uuid;
  h2 uuid;
  na_token text;
  saved jsonb;
  dish uuid;
  variant uuid;
  lines jsonb;
  bill uuid;
  split jsonb;
  outcome text;
  view jsonb;
  counted bigint;
begin
  perform pg_temp.act_as(owner_id);
  yard := (app.save_floor(null, 'Yard', 'counter')).id;
  na := (app.save_table(null, yard, 'NA-1', 4)).id;
  na2 := (app.save_table(null, yard, 'NA-2', 4)).id;
  h := (app.save_table(null, ac_room, 'PX-1', 4)).id;
  h2 := (app.save_table(null, ac_room, 'PX-2', 4)).id;

  -- One call saves the dish and a price for each room.
  saved := app.save_dish(
    null, 'Price test dish', null, kitchen, 'veg', '', 500, false, '', true, true, '',
    10000,
    jsonb_build_array(
      jsonb_build_object('floor_id', ac_room, 'price_paise', 12000),
      jsonb_build_object('floor_id', yard, 'price_paise', 9000)
    )
  );
  dish := (saved->>'item_id')::uuid;
  variant := (saved->>'variant_id')::uuid;
  lines := jsonb_build_array(
    jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)
  );
  return next is(
    pg_temp.prices((app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[])->>'id')::uuid),
    array[10000::bigint],
    'takeaway pays the dish''s own price'
  );

  -- Items added to an open bill pay the price of its room.
  bill := (app.place_order(h, 'dine_in', lines, null, null, '{}'::uuid[])->>'id')::uuid;
  perform app.add_items(bill, lines);
  return next is(
    pg_temp.prices(bill), array[12000::bigint, 12000::bigint],
    'an item added to an AC bill pays the AC price'
  );
  bill := (app.open_table(na)->>'id')::uuid;
  perform app.add_items(bill, lines);
  return next is(
    pg_temp.prices(bill), array[9000::bigint],
    'an item added to a Non-AC bill pays the Non-AC price'
  );

  -- A bill that moves: what was ordered keeps its price, what comes next does not.
  perform app.move_table(bill, h2);
  perform app.add_items(bill, lines);
  return next is(
    pg_temp.prices(bill), array[9000::bigint, 12000::bigint],
    'after a move only new items pay the new room''s price'
  );

  -- One bill for each counter.
  execute 'reset role';
  update public.restaurants set bill_by_counter = true where id = restaurant;
  perform pg_temp.act_as(owner_id);
  split := app.place_order(na2, 'dine_in', lines, null, null, '{}'::uuid[]);
  return next is(
    pg_temp.prices((split->>'id')::uuid), array[9000::bigint],
    'counter bills pay the price of the table''s room'
  );
  split := app.place_order(null, 'dine_in', lines, null, null, '{}'::uuid[], yard, 'non_ac');
  return next is(
    pg_temp.prices((split->>'id')::uuid), array[9000::bigint],
    'and so do counter bills in a Non-AC room without a table'
  );
  execute 'reset role';
  update public.restaurants set bill_by_counter = false where id = restaurant;

  -- The dish and its prices are saved together, or not at all.
  perform pg_temp.act_as(owner_id);
  begin
    perform app.save_dish(
      null, 'Half a dish', null, kitchen, 'veg', '', 500, false, '', true, true, '',
      10000,
      jsonb_build_array(jsonb_build_object('floor_id', ac_room, 'price_paise', -1))
    );
    outcome := 'OK';
  exception when others then
    outcome := sqlstate;
  end;
  return next is(outcome, '23514', 'a wrong room price is refused');
  return next is(
    (select count(*) from public.menu_items where name = 'Half a dish'), 0::bigint,
    'and nothing of that dish is saved'
  );

  -- An empty room price goes back to the dish's own price. The old dine-in
  -- price, which no screen shows, does not come in between.
  execute 'reset role';
  insert into public.price_list_items (restaurant_id, price_list_id, variant_id, price_paise)
  select restaurant, list.id, variant, 15000
  from public.price_lists as list
  where list.restaurant_id = restaurant
    and list.order_type = 'dine_in' and list.floor_id is null;
  perform pg_temp.act_as(owner_id);
  perform app.save_dish(
    dish, 'Price test dish', null, kitchen, 'veg', '', 500, false, '', true, true, '',
    11000,
    jsonb_build_array(
      jsonb_build_object('floor_id', ac_room, 'price_paise', 12000),
      jsonb_build_object('floor_id', yard, 'price_paise', null)
    )
  );
  execute 'reset role';
  return next is(
    array[
      app.menu_price_paise(restaurant, 'dine_in', variant, null, 11000, yard),
      app.menu_price_paise(restaurant, 'dine_in', variant, null, 11000, ac_room)
    ],
    array[11000::bigint, 12000::bigint],
    'an empty room price means the dish''s own price'
  );
  return next is(
    (select count(*) from public.menu_item_variants where item_id = dish), 1::bigint,
    'saving again changes the same dish'
  );

  -- A guest is not charged a price they did not see.
  na_token := (
    select qr_token from public.dining_tables where floor_id = yard and name = 'NA-1'
  );
  view := app.place_customer_order(
    na_token,
    jsonb_build_array(jsonb_build_object(
      'variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1, 'seen_unit_paise', 9000
    )),
    '203.0.113.5'
  );
  return next is(view->>'code', 'prices_changed', 'an old price is not accepted');
  select count(*) into counted
  from public.bills where table_id = na and status = 'open';
  return next is(counted, 0::bigint, 'and nothing was ordered');
  view := app.place_customer_order(
    na_token,
    jsonb_build_array(jsonb_build_object(
      'variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1, 'seen_unit_paise', 'x'
    )),
    '203.0.113.5'
  );
  return next is(view->>'code', 'prices_changed', 'nonsense is not a price');
  view := app.place_customer_order(
    na_token,
    jsonb_build_array(jsonb_build_object(
      'variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 2, 'seen_unit_paise', 11000
    )),
    '203.0.113.5'
  );
  return next ok(view ? 'orderRef', 'the price on screen is accepted');
  return next ok(
    app.place_customer_order(na_token, lines, '203.0.113.5') ? 'orderRef',
    'a page from before this change can still order'
  );
  return next is(
    (
      select array_agg(line.unit_price_paise order by line.sort_order)
      from public.bill_lines as line
      join public.bills as open_bill on open_bill.id = line.bill_id
      where open_bill.table_id = na and open_bill.status = 'open' and line.kind = 'item'
    ),
    array[11000::bigint, 11000::bigint],
    'both at the price of the room'
  );

  -- A cashier cannot change prices.
  perform pg_temp.act_as('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3');
  begin
    perform app.save_dish(
      dish, 'Cheap dish', null, kitchen, 'veg', '', 500, false, '', true, true, '', 1, '[]'::jsonb
    );
    outcome := 'OK';
  exception when others then
    outcome := sqlstate;
  end;
  return next is(outcome, '42501', 'a cashier cannot save a dish');
  execute 'reset role';
  return next ok(
    not has_function_privilege(
      'anonymous',
      'app.save_dish(uuid, text, uuid, uuid, public.diet_kind, text, integer, boolean, text, boolean, boolean, text, bigint, jsonb)',
      'execute'
    ),
    'guests cannot save a dish'
  );
end;
$$;

select * from pg_temp.dish_checks();

select * from finish();

rollback;
