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

select is(
  pg_temp.as_owner($sql$
    select app.save_menu_item(
      null,
      'No station',
      null,
      null,
      'veg',
      null,
      0,
      false,
      null,
      true,
      true,
      null
    )
  $sql$),
  '23502',
  'an item without a station cannot be saved'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_order_price(
      'dine_in',
      '11111111-1111-4111-8111-11111111aa04',
      null,
      15000
    )
  $sql$),
  'OK',
  'dine-in variant price is saved'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_order_price(
      'delivery',
      '11111111-1111-4111-8111-11111111aa04',
      null,
      8000
    )
  $sql$),
  'OK',
  'delivery variant price is saved'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_order_price(
      'dine_in',
      null,
      '11111111-1111-4111-8111-11111111aa06',
      3000
    )
  $sql$),
  'OK',
  'dine-in add-on price is saved'
);

select is(
  pg_temp.as_owner($sql$
    select app.set_order_price(
      'delivery',
      null,
      '11111111-1111-4111-8111-11111111aa06',
      1000
    )
  $sql$),
  'OK',
  'delivery add-on price is saved'
);

create temporary table pg_temp.quotes (
  order_type text,
  total bigint
);

do $$
declare
  dine jsonb;
  delivery jsonb;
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
  dine := app.quote_menu_line(
    '11111111-1111-4111-8111-11111111aa04',
    array['11111111-1111-4111-8111-11111111aa06']::uuid[],
    'dine_in'
  );
  delivery := app.quote_menu_line(
    '11111111-1111-4111-8111-11111111aa04',
    array['11111111-1111-4111-8111-11111111aa06']::uuid[],
    'delivery'
  );
  execute 'reset role';
  insert into pg_temp.quotes (order_type, total)
  values
    ('dine_in', (dine->>'total_paise')::bigint),
    ('delivery', (delivery->>'total_paise')::bigint);
end
$$;

select is(
  (select total from pg_temp.quotes where order_type = 'dine_in'),
  18000::bigint,
  'dine-in is the variant override plus the add-on override'
);

select is(
  (select total from pg_temp.quotes where order_type = 'delivery'),
  9000::bigint,
  'delivery uses its own variant and add-on prices'
);

select ok(
  (select total from pg_temp.quotes where order_type = 'dine_in')
    <> (select total from pg_temp.quotes where order_type = 'delivery'),
  'dine-in and delivery totals differ'
);

select * from finish();

rollback;
