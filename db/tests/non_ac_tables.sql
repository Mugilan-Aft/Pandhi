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

create function pg_temp.room_of(p_bill uuid)
returns text
language sql
security definer
as $$
  select concat_ws('/', bill.service_area, room.name, tbl.name)
  from public.bills as bill
  left join public.floors as room on room.id = bill.floor_id
  left join public.dining_tables as tbl on tbl.id = bill.table_id
  where bill.id = p_bill
$$;

create function pg_temp.table_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  ac_room uuid := '11111111-1111-4111-8111-1111111111f1';
  ac_name text := (select name from public.floors
    where id = '11111111-1111-4111-8111-1111111111f1');
  annex uuid;
  na1 uuid;
  na2 uuid;
  h uuid;
  h_name text;
  lines jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 2
    )
  );
  bill uuid;
  copy uuid;
  outcome text;
begin
  select id, name into h, h_name
  from public.dining_tables
  where floor_id = ac_room and active
    and not exists (
      select 1 from public.bills where table_id = dining_tables.id and status = 'open'
    )
  order by sort_order
  limit 1;

  perform pg_temp.act_as(owner_id);
  annex := (app.save_floor(null, 'Annex', 'counter')).id;
  na1 := (app.save_table(null, annex, 'NA-1', 4)).id;
  return next ok(na1 is not null, 'a Non-AC room can have a table');
  na2 := (select id from app.create_tables_bulk(annex, 'NB-', 2, 1, 4) limit 1);
  return next ok(na2 is not null, 'and tables in bulk');

  -- Billing at a Non-AC table, without saying anything about the room.
  bill := (app.place_order(na1, 'dine_in', lines, null, null, '{}'::uuid[])->>'id')::uuid;
  return next is(
    pg_temp.room_of(bill), 'non_ac/Annex/NA-1',
    'a bill at a Non-AC table is Non-AC, with its room and its table'
  );
  execute 'reset role';
  return next is(
    (select status::text from public.dining_tables where id = na1), 'occupied',
    'the Non-AC table is occupied'
  );
  perform pg_temp.act_as(owner_id);

  -- As the checkout sends it.
  copy := (app.place_order(
    na2, 'dine_in', lines, null, null, '{}'::uuid[], annex, 'non_ac'
  )->>'id')::uuid;
  return next is(
    pg_temp.room_of(copy), 'non_ac/Annex/' || (
      select name from public.dining_tables where id = na2
    ),
    'a table and "Non-AC" together are accepted'
  );
  begin
    perform app.place_order(h, 'dine_in', lines, null, null, '{}'::uuid[], null, 'non_ac');
    outcome := 'OK';
  exception when others then
    outcome := sqlstate || ' ' || sqlerrm;
  end;
  return next is(
    outcome, '23514 That table is in another room',
    'an AC table cannot be billed as Non-AC'
  );
  begin
    perform app.place_order(
      (select id from public.dining_tables where floor_id = annex and name = 'NB-2'),
      'dine_in', lines, null, null, '{}'::uuid[], null, 'ac'
    );
    outcome := 'OK';
  exception when others then
    outcome := sqlstate || ' ' || sqlerrm;
  end;
  return next is(
    outcome, '23514 That table is in another room',
    'a Non-AC table cannot be billed as AC'
  );

  -- No table at all: as before.
  return next is(
    pg_temp.room_of((app.place_order(
      null, 'dine_in', lines, null, null, '{}'::uuid[], annex, 'non_ac'
    )->>'id')::uuid),
    'non_ac/Annex',
    'Non-AC without a table still works'
  );
  return next is(
    pg_temp.room_of((app.place_order(
      null, 'dine_in', lines, null, null, '{}'::uuid[], null, 'non_ac'
    )->>'id')::uuid),
    'non_ac',
    'Non-AC without a table and without a room still works'
  );
  begin
    perform app.place_order(null, 'dine_in', lines, null, null, '{}'::uuid[], ac_room, 'ac');
    outcome := 'OK';
  exception when others then
    outcome := sqlstate;
  end;
  return next is(outcome, '23502', 'AC still needs a table');

  -- Every other way a bill is made or moved.
  copy := (app.open_table(h)->>'id')::uuid;
  return next is(
    pg_temp.room_of(copy), 'ac/' || ac_name || '/' || h_name,
    'a bill opened on the floor map has its room'
  );
  perform app.add_items(copy, lines);
  perform app.move_table(
    copy, (select id from public.dining_tables where floor_id = annex and name = 'NB-2')
  );
  return next is(
    pg_temp.room_of(copy), 'non_ac/Annex/NB-2',
    'a bill moved to a Non-AC table becomes Non-AC'
  );
  perform app.move_table(copy, h);
  return next is(
    pg_temp.room_of(copy), 'ac/' || ac_name || '/' || h_name,
    'and AC again when it moves back'
  );

  -- The room changes its type while a bill is open.
  perform app.save_floor(annex, 'Annex', 'table');
  return next is(
    pg_temp.room_of(bill), 'non_ac/Annex/NA-1',
    'an open bill keeps what it was made as'
  );
  return next ok(
    (select service_mode from public.floors where id = annex) = 'table',
    'a room with tables can change its type'
  );
  perform app.save_floor(annex, 'Annex', 'counter');

  -- A guest's order takes the room of the table. (QR ordering in Non-AC rooms
  -- is switched on later; this is the AC side.)
  perform app.open_shift(
    (select id from public.terminals
     where restaurant_id = restaurant and name = 'Annamithra till'),
    0
  );
  perform app.settle_bill(
    bill,
    jsonb_build_array(jsonb_build_object(
      'method', 'cash',
      'amount_paise', (select total_paise from public.bills where id = bill)
    ))
  );
  perform app.reissue_bill(bill, 'wrong_item', 'Edited', '1111');
  execute 'reset role';
  return next is(
    (select pg_temp.room_of(id) from public.bills where replaces_bill_id = bill),
    'non_ac/Annex/NA-1',
    'an edited bill keeps the room and the area of the first one'
  );

  perform pg_temp.act_as(owner_id);
  bill := (select id from public.bills where table_id = na2 and status = 'open');
  perform app.settle_bill(
    bill,
    jsonb_build_array(jsonb_build_object(
      'method', 'cash',
      'amount_paise', (select total_paise from public.bills where id = bill)
    ))
  );
  return next is(
    (
      select entry->>'tableName'
      from jsonb_array_elements(
        app.bulk_settled_bills(current_date - 2, current_date + 2, null, null)->'bills'
      ) as entry
      where entry->>'billId' = bill::text
    ),
    'Non-AC: ' || (select name from public.dining_tables where id = na2),
    'the bill list names the Non-AC table'
  );
  execute 'reset role';
end;
$$;

select * from pg_temp.table_checks();

select * from finish();

rollback;
