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

-- Masala dosa (Annamithra) starts with one active "Regular" variant.
select is(
  (
    select count(*)::integer
    from public.menu_item_variants
    where item_id = '11111111-1111-4111-8111-11111111aa03'
      and active
  ),
  1,
  'a seeded item has exactly one active variant'
);

select is(
  app.item_default_variant('11111111-1111-4111-8111-11111111aa03'),
  '11111111-1111-4111-8111-11111111aa04'::uuid,
  'item_default_variant returns the active variant'
);

-- Saving a "new" variant for an item updates its single price instead.
select is(
  pg_temp.as_owner($sql$
    select app.save_variant(
      null,
      '11111111-1111-4111-8111-11111111aa03',
      'Large',
      13500,
      null
    )
  $sql$),
  'OK',
  'saving a price for an item with a variant succeeds'
);

select is(
  (
    select count(*)::integer
    from public.menu_item_variants
    where item_id = '11111111-1111-4111-8111-11111111aa03'
      and active
  ),
  1,
  'saving a price never adds a second active variant'
);

select is(
  (
    select price_paise
    from public.menu_item_variants
    where id = '11111111-1111-4111-8111-11111111aa04'
  ),
  13500::bigint,
  'the single variant carries the new price'
);

select is(
  (
    select name
    from public.menu_item_variants
    where id = '11111111-1111-4111-8111-11111111aa04'
  ),
  'Regular',
  'the single variant keeps its Regular name'
);

-- A second active variant is refused by the partial unique index.
select throws_ok(
  $sql$
    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise
    )
    values (
      '11111111-1111-4111-8111-111111111111',
      '11111111-1111-4111-8111-11111111aa03',
      'Small',
      9000
    )
  $sql$,
  '23505',
  null,
  'an item cannot hold two active variants'
);

-- An inactive extra is allowed (history), and never chosen as default.
insert into public.menu_item_variants (
  restaurant_id, item_id, name, price_paise, active
)
values (
  '11111111-1111-4111-8111-111111111111',
  '11111111-1111-4111-8111-11111111aa03',
  'Old size',
  7000,
  false
);

select is(
  app.item_default_variant('11111111-1111-4111-8111-11111111aa03'),
  '11111111-1111-4111-8111-11111111aa04'::uuid,
  'an inactive variant is never the default'
);

select is(
  pg_temp.as_owner($sql$
    select app.save_variant(
      null,
      (
        select id from public.menu_items
        where restaurant_id = '11111111-1111-4111-8111-111111111111'
          and name = 'Lime soda'
      ),
      '',
      6000,
      null
    )
  $sql$),
  'OK',
  'saving a price for Lime soda succeeds'
);

select is(
  (
    select count(*)::integer
    from public.menu_item_variants
    where item_id = '11111111-1111-4111-8111-11111111aa12'
      and active
  ),
  1,
  'Lime soda still has one active variant'
);

select * from finish();

rollback;
