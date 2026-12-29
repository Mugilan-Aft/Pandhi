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

-- Non-AC needs no room: remove every counter room first.
delete from public.floors
where restaurant_id = '11111111-1111-4111-8111-111111111111'
  and service_mode = 'counter';

select is(
  (
    select count(*)::int from public.floors
    where restaurant_id = '11111111-1111-4111-8111-111111111111'
      and service_mode = 'counter'
  ),
  0,
  'the restaurant has no Non-AC room'
);

select is(
  pg_temp.as_owner($sql$
    insert into placed
    select app.place_register(
      null,
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null,
      null,
      'non_ac'
    )
  $sql$),
  'OK',
  'a Non-AC sale needs no Non-AC room and no table'
);

select is(
  (
    select row(order_type::text, table_id, service_area)::text
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  row('dine_in', null::uuid, 'non_ac')::text,
  'the Non-AC bill is dine-in, without a table, in the non_ac area'
);

select is(
  pg_temp.as_owner($sql$
    select app.place_register(
      null,
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null,
      null,
      'ac'
    )
  $sql$),
  '23502',
  'AC dine-in still needs a table'
);

select is(
  pg_temp.as_owner($sql$
    select app.place_register(
      null,
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null
    )
  $sql$),
  '23502',
  'dine-in without a table or a service area still needs a table'
);

select is(
  pg_temp.as_owner($sql$
    select app.place_register(
      (
        select id from public.dining_tables
        where restaurant_id = '11111111-1111-4111-8111-111111111111'
          and active
        limit 1
      ),
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null,
      null,
      'non_ac'
    )
  $sql$),
  '23514',
  'an AC table cannot be billed as Non-AC'
);

select is(
  pg_temp.as_owner($sql$
    select app.place_register(
      null,
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null,
      null,
      'garden'
    )
  $sql$),
  '22023',
  'an unknown service area is refused'
);

delete from placed;
select is(
  pg_temp.as_owner($sql$
    insert into placed
    select app.place_register(
      (
        select id from public.dining_tables
        where restaurant_id = '11111111-1111-4111-8111-111111111111'
          and active
          and not exists (
            select 1 from public.bills
            where bills.table_id = dining_tables.id and bills.status = 'open'
          )
        limit 1
      ),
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
  'an AC table sale is placed'
);

select is(
  (
    select service_area
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  'ac',
  'a bill at a table is in the AC area'
);

delete from placed;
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
  'a takeaway sale is placed'
);

select is(
  (
    select service_area
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  null,
  'takeaway has no service area'
);

select * from finish();
rollback;
