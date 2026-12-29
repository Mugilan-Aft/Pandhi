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


-- An owner adds a Non-AC (counter) room.
create temporary table saved_room (id uuid) on commit drop;
grant all on saved_room to authenticated;

select is(
  pg_temp.as_owner($sql$
    insert into saved_room
    select (app.save_floor(null, 'Non-AC Annex', 'counter')).id
  $sql$),
  'OK',
  'an owner saves a Non-AC room'
);

select is(
  (select service_mode from public.floors where id = (select id from saved_room)),
  'counter',
  'the room is counter service'
);

select is(
  pg_temp.as_owner($sql$
    select app.save_floor(null, 'Patio', 'garden')
  $sql$),
  '23514',
  'an unknown room type is refused'
);

select lives_ok(
  $sql$
    insert into public.dining_tables (restaurant_id, floor_id, name)
    values (
      '11111111-1111-4111-8111-111111111111',
      (select id from saved_room),
      'N1'
    )
  $sql$,
  'a Non-AC room can hold a table'
);

-- Dine-in in the Non-AC room needs no table and records the room.
create temporary table placed (bill jsonb) on commit drop;
grant all on placed to authenticated;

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
      (select id from saved_room)
    )
  $sql$),
  'OK',
  'a Non-AC dine-in bill is placed without a table'
);

select is(
  (
    select floor_id
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  (select id from saved_room),
  'the bill records its room'
);

select is(
  (
    select table_id
    from public.bills
    where id = ((select bill from placed)->>'id')::uuid
  ),
  null::uuid,
  'the Non-AC bill has no table'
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
      '11111111-1111-4111-8111-1111111111f1'
    )
  $sql$),
  '23502',
  'AC dine-in still needs a table'
);

select is(
  pg_temp.as_owner($sql$
    select app.place_register(
      (
        select id from public.dining_tables
        where floor_id = '11111111-1111-4111-8111-1111111111f1'
        limit 1
      ),
      'dine_in',
      '[{"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 1}]'::jsonb,
      null,
      null,
      '{}'::uuid[],
      null,
      null,
      (select id from saved_room)
    )
  $sql$),
  '23514',
  'a table from another room is refused'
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
      '22222222-2222-4222-8222-2222222222f1'
    )
  $sql$),
  'P0002',
  'another restaurant''s room is not found'
);

select is(
  pg_temp.as_owner($sql$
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
  'takeaway without a room still works'
);

select * from finish();

rollback;
