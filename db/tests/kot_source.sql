begin;

select no_plan();

create function pg_temp.as_owner(p_sql text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  outcome text;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      'role', 'authenticated'
    )::text,
    true
  );
  perform set_config(
    'request.jwt.claim.sub',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    true
  );
  execute 'set local role authenticated';
  begin
    execute p_sql;
    outcome := 'OK';
  exception
    when others then
      outcome := sqlstate;
  end;
  execute 'reset role';
  return outcome;
end;
$$;

create temporary table placed (bill jsonb) on commit drop;
grant all on placed to authenticated;

-- QR orders go straight to the kitchen in this test.
update public.restaurants
set approve_customer_orders = false, kds_show_counter_orders = false
where id = '11111111-1111-4111-8111-111111111111';

-- 1. A counter sale: its ticket is "counter" and stays off the board.
select is(
  pg_temp.as_owner($sql$
    insert into placed
    select app.place_register(
      null,
      'takeaway',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null
    )
  $sql$),
  'OK',
  'a counter sale is placed'
);

select ok(
  exists (
    select 1 from public.kots
    where bill_id = ((select bill from placed)->>'id')::uuid
  ),
  'the counter sale still creates a kitchen ticket'
);

select is(
  (
    select array_agg(distinct source)
    from public.kots
    where bill_id = ((select bill from placed)->>'id')::uuid
  ),
  array['counter'],
  'its ticket source is counter'
);

select is(
  (
    select count(*)::int from public.kot_board
    where bill_id = ((select bill from placed)->>'id')::uuid
  ),
  0,
  'a counter ticket is not on the kitchen board'
);

-- 2. "Show counter orders on the kitchen screen" brings it back.
select is(
  pg_temp.as_owner($sql$
    select app.save_kitchen_settings(true, true)
  $sql$),
  'OK',
  'the owner turns on counter orders for the kitchen screen'
);

select ok(
  (
    select count(*)::int from public.kot_board
    where bill_id = ((select bill from placed)->>'id')::uuid
  ) > 0,
  'with the setting on, the counter ticket is on the board'
);

select is(
  pg_temp.as_owner($sql$
    select app.save_kitchen_settings(false, true)
  $sql$),
  'OK',
  'and turns it off again'
);

-- 3. A QR order: its ticket is "customer_qr" and is on the board.
create temporary table qr_table on commit drop as
select id, qr_token, floor_id
from public.dining_tables as tbl
where tbl.restaurant_id = '11111111-1111-4111-8111-111111111111'
  and tbl.active
  and exists (
    select 1 from public.floors as room
    where room.id = tbl.floor_id and room.service_mode = 'table'
  )
  and not exists (
    select 1 from public.bills
    where bills.table_id = tbl.id and bills.status = 'open'
  )
limit 1;

delete from placed;
insert into placed
select app.place_customer_order(
  (select qr_token from qr_table),
  '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
  '127.0.0.1'
);

create temporary table qr_bill on commit drop as
select bill_id as id
from public.customer_orders
where table_id = (select id from qr_table)
order by created_at desc
limit 1;
grant select on qr_bill to authenticated;

select is(
  (
    select array_agg(distinct kot.source)
    from public.kots as kot
    where kot.bill_id = (select id from qr_bill)
  ),
  array['customer_qr'],
  'a QR order ticket source is customer_qr'
);

select ok(
  (
    select count(*)::int
    from public.kot_board as board
    where board.bill_id = (select id from qr_bill)
  ) > 0,
  'a QR order ticket is on the kitchen board'
);

select is(
  (
    select row(bill.service_area, bill.floor_id = (select floor_id from qr_table))::text
    from public.bills as bill
    where bill.id = (select id from qr_bill)
  ),
  row('ac', true)::text,
  'a QR bill is in the AC room'
);

-- 4. Counter lines added to a QR bill get their own counter ticket.
select is(
  pg_temp.as_owner($sql$
    select app.add_items(
      (select id from qr_bill),
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb
    )
  $sql$),
  'OK',
  'staff add an item to the QR bill at the counter'
);

select is(
  (
    select array_agg(distinct kot.source order by kot.source)
    from public.kots as kot
    where kot.bill_id = (select id from qr_bill)
  ),
  array['counter', 'customer_qr'],
  'the counter item is on a separate counter ticket'
);

-- 5. QR links work for every active table, in both kinds of room.
select lives_ok(
  format('select app.customer_menu(%L)', (select qr_token from qr_table)),
  'an active AC table token opens the menu'
);

update public.dining_tables set active = false
where id = (select id from qr_table);

select throws_ok(
  format('select app.customer_menu(%L)', (select qr_token from qr_table)),
  '42501',
  'This table link is not valid',
  'an inactive table token is refused'
);

select throws_ok(
  format('select app.table_for_token(%L)', (select qr_token from qr_table)),
  '42501',
  'This table link is not valid',
  'the table lookup refuses it too'
);

select throws_ok(
  format('select app.request_bill(%L)', (select qr_token from qr_table)),
  '42501',
  'This table link is not valid',
  'so does the bill request'
);

-- A table in a Non-AC room works the same, at that room's prices.
insert into public.floors (restaurant_id, name, service_mode)
values ('11111111-1111-4111-8111-111111111111', 'Non-AC Test Room', 'counter');
insert into public.dining_tables (restaurant_id, floor_id, name)
values (
  '11111111-1111-4111-8111-111111111111',
  (select id from public.floors where name = 'Non-AC Test Room'),
  'NA1'
);
create temporary table na_table on commit drop as
select id, qr_token, floor_id from public.dining_tables where name = 'NA1';
insert into public.price_lists (restaurant_id, order_type, name, floor_id)
select '11111111-1111-4111-8111-111111111111', 'dine_in', 'Non-AC Test Room', floor_id
from na_table;
insert into public.price_list_items (restaurant_id, price_list_id, variant_id, price_paise)
select '11111111-1111-4111-8111-111111111111', list.id,
  '11111111-1111-4111-8111-11111111aa04', 9000
from public.price_lists as list
where list.floor_id = (select floor_id from na_table);

select is(
  (
    select (variant->>'pricePaise')::bigint
    from jsonb_array_elements(
      app.customer_menu((select qr_token from na_table))->'items'
    ) as item,
    jsonb_array_elements(item->'variants') as variant
    where variant->>'id' = '11111111-1111-4111-8111-11111111aa04'
  ),
  9000::bigint,
  'a Non-AC table opens the menu at the Non-AC price'
);

create temporary table na_order (view jsonb) on commit drop;
insert into na_order
select app.place_customer_order(
  (select qr_token from na_table),
  '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
  '127.0.0.2'
);

select is(
  (
    select row(bill.service_area, bill.floor_id, line.unit_price_paise)::text
    from public.bills as bill
    join public.bill_lines as line on line.bill_id = bill.id and line.kind = 'item'
    where bill.table_id = (select id from na_table)
  ),
  row('non_ac', (select floor_id from na_table), 9000::bigint)::text,
  'its order is a Non-AC bill at the Non-AC price'
);

select is(
  (
    select kot.source
    from public.kots as kot
    join public.bills as bill on bill.id = kot.bill_id
    where bill.table_id = (select id from na_table)
  ),
  'customer_qr',
  'and it has a kitchen ticket'
);

select is(
  app.customer_order_status(
    (select qr_token from na_table), (select view->>'orderRef' from na_order)
  )->>'orderRef',
  (select view->>'orderRef' from na_order),
  'the guest can follow the order'
);
select lives_ok(
  format('select app.customer_service_request(%L, %L, %L)',
    (select qr_token from na_table), 'call_staff', '127.0.0.2'),
  'call staff works there'
);
select lives_ok(
  format('select app.request_bill(%L)', (select qr_token from na_table)),
  'and so does asking for the bill'
);

-- The printed card follows its table.
update public.floors set service_mode = 'table'
where id = (select floor_id from na_table);
select lives_ok(
  format('select app.customer_menu(%L)', (select qr_token from na_table)),
  'the same card works after the room changed its type'
);
update public.dining_tables
set floor_id = (select floor_id from qr_table)
where id = (select id from na_table);
select isnt(
  (
    select (variant->>'pricePaise')::bigint
    from jsonb_array_elements(
      app.customer_menu((select qr_token from na_table))->'items'
    ) as item,
    jsonb_array_elements(item->'variants') as variant
    where variant->>'id' = '11111111-1111-4111-8111-11111111aa04'
  ),
  9000::bigint,
  'a table moved to another room shows that room''s price on the same card'
);

select throws_ok(
  $sql$select app.customer_menu('no-such-token')$sql$,
  '42501',
  'This table link is not valid',
  'an unknown token is still just invalid'
);

select * from finish();
rollback;
