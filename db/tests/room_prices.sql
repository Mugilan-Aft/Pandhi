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

create function pg_temp.as_user(p_user uuid, p_sql text)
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
      'sub', p_user::text,
      'role', 'authenticated'
    )::text,
    true
  );
  perform set_config(
    'request.jwt.claim.sub',
    p_user::text,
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

create function pg_temp.owner_quote(p_floor uuid, p_type public.order_type)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  result jsonb;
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
  result := app.preview_bill(
    '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
    p_type,
    '{}'::uuid[],
    null,
    p_floor
  );
  execute 'reset role';
  return (result->>'subtotal_paise')::bigint;
end;
$$;


select is(
  pg_temp.as_owner($sql$
    select app.set_room_price(
      '11111111-1111-4111-8111-1111111111f1',
      '11111111-1111-4111-8111-11111111aa04',
      15000
    )
  $sql$),
  'OK',
  'an owner sets the AC hall price'
);

select is(
  pg_temp.owner_quote('11111111-1111-4111-8111-1111111111f1', 'dine_in'),
  15000::bigint,
  'dine-in in the AC hall quotes the room price'
);

select is(
  pg_temp.owner_quote(null, 'dine_in'),
  (
    select app.menu_price_paise(
      '11111111-1111-4111-8111-111111111111',
      'dine_in',
      '11111111-1111-4111-8111-11111111aa04',
      null,
      (select price_paise from public.menu_item_variants
       where id = '11111111-1111-4111-8111-11111111aa04')
    )
  ),
  'dine-in without a room keeps the dine-in price'
);

select isnt(
  pg_temp.owner_quote(null, 'dine_in'),
  15000::bigint,
  'the room price does not leak into other dine-in bills'
);

select is(
  pg_temp.owner_quote('11111111-1111-4111-8111-1111111111f1', 'takeaway'),
  (
    select app.menu_price_paise(
      '11111111-1111-4111-8111-111111111111',
      'takeaway',
      '11111111-1111-4111-8111-11111111aa04',
      null,
      (select price_paise from public.menu_item_variants
       where id = '11111111-1111-4111-8111-11111111aa04')
    )
  ),
  'takeaway keeps the takeaway price even with a room'
);

-- A bill placed at an AC table is priced from that table's room.
insert into public.dining_tables (restaurant_id, floor_id, name, qr_token)
values (
  '11111111-1111-4111-8111-111111111111',
  '11111111-1111-4111-8111-1111111111f1',
  'ZZ-room-price',
  'zz-room-price-token'
);

create temporary table placed (bill jsonb) on commit drop;
grant all on placed to authenticated;

select is(
  pg_temp.as_owner($sql$
    insert into placed
    select app.place_register(
      (select id from public.dining_tables where name = 'ZZ-room-price'),
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null
    )
  $sql$),
  'OK',
  'a dine-in bill is placed at an AC table'
);

select is(
  (
    select subtotal_paise
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  15000::bigint,
  'the placed bill uses the AC hall price'
);

select isnt(
  ((select bill from placed)->>'bill_no'),
  null,
  'the AC bill still gets a bill number'
);

-- Bulk: base price plus 10%, rounded half up, computed in Postgres.
select is(
  pg_temp.as_owner($sql$
    select app.set_room_prices_from_base(
      '11111111-1111-4111-8111-1111111111f1',
      1000
    )
  $sql$),
  'OK',
  'an owner sets AC prices from base plus 10%'
);

select is(
  pg_temp.owner_quote('11111111-1111-4111-8111-1111111111f1', 'dine_in'),
  (
    select (price_paise * 11000 + 5000) / 10000
    from public.menu_item_variants
    where id = '11111111-1111-4111-8111-11111111aa04'
  ),
  'the AC price is base plus 10%'
);

select is(
  pg_temp.as_user(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
    $sql$
      select app.set_room_price(
        '11111111-1111-4111-8111-1111111111f1',
        '11111111-1111-4111-8111-11111111aa04',
        1
      )
    $sql$
  ),
  '42501',
  'a cashier cannot set room prices'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_room_price(
      '22222222-2222-4222-8222-2222222222f1',
      '11111111-1111-4111-8111-11111111aa04',
      1
    )
  $sql$),
  'P0002',
  'another restaurant''s room is not found'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_order_price(
      'delivery',
      '11111111-1111-4111-8111-11111111aa04',
      null,
      14000
    )
  $sql$),
  'OK',
  'order-type prices still save beside room lists'
);

select * from finish();

rollback;
