begin;

select no_plan();

create function pg_temp.kitchen_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  kitchen uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4';
  table_h3 uuid;
  placed jsonb;
  split jsonb;
  kitchen_item uuid;
  bar_item uuid;
  bumped jsonb;
  opened_bill uuid;
  kitchen_kot uuid;
  bar_kot uuid;
  lines jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 1
    ),
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa13',
      'addon_ids', '[]'::jsonb,
      'qty', 1
    )
  );
begin
  select id into table_h3 from public.dining_tables where qr_token = 'harbour-table-3';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_h3, 'dine_in', lines, null, null, '{}'::uuid[]);
  execute 'reset role';

  opened_bill := (placed->>'id')::uuid;
  return next is(
    (
      select count(*)::integer
      from public.kots as kot
      where kot.bill_id = opened_bill
    ),
    2,
    'one order prints a KOT for each station'
  );

  select kot.id into kitchen_kot
  from public.kots as kot
  join public.stations as station on station.id = kot.station_id
  where kot.bill_id = opened_bill
    and station.name = 'Kitchen';
  select kot.id into bar_kot
  from public.kots as kot
  join public.stations as station on station.id = kot.station_id
  where kot.bill_id = opened_bill
    and station.name = 'Bar';
  select item.id into kitchen_item
  from public.kot_items as item
  where item.kot_id = kitchen_kot;
  select item.id into bar_item
  from public.kot_items as item
  where item.kot_id = bar_kot;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', kitchen, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', kitchen::text, true);
  execute 'set local role authenticated';
  bumped := app.bump_kot_item(kitchen_item);
  return next is(bumped->>'status', 'preparing', 'a bump moves only the tapped item');
  return next is(
    (select status::text from public.kot_items where id = bar_item),
    'new',
    'the bar board stays new when the kitchen item is bumped'
  );
  return next is(
    app.derive_kot_status(kitchen_kot)::text,
    'preparing',
    'the kitchen ticket status comes from its items'
  );
  return next is(
    app.derive_kot_status(bar_kot)::text,
    'new',
    'the bar ticket status comes from its items'
  );
  return next is(
    app.derive_bill_kitchen_status(opened_bill)::text,
    'new',
    'the bill kitchen status is the least advanced item'
  );
  perform app.bump_kot_item(kitchen_item);
  perform app.bump_kot_item(kitchen_item);
  begin
    perform app.set_kot_item_status(kitchen_item, 'new');
    return next ok(false, 'served moved back to new');
  exception
    when others then
      return next is(
        sqlerrm,
        'That status change is not allowed',
        'served cannot move back to new'
      );
  end;
  execute 'reset role';

  update public.restaurants
  set bill_by_counter = true
  where id = '11111111-1111-4111-8111-111111111111';
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  split := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  execute 'reset role';
  return next is(
    jsonb_array_length(split->'bills'),
    2,
    'counter billing issues one bill per station'
  );
  return next ok(
    (split->'bills'->0->>'bill_no') like 'H_/%'
      and (split->'bills'->1->>'bill_no') like 'H_/%'
      and (split->'bills'->0->>'bill_no') <> (split->'bills'->1->>'bill_no'),
    'each counter keeps its own bill series'
  );
end;
$$;

select * from pg_temp.kitchen_checks();

select * from finish();

rollback;
