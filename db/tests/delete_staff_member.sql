begin;

select no_plan();

-- Runs p_sql as a signed-in user and returns 'OK' or the error's SQLSTATE.
create function pg_temp.as_user(p_user uuid, p_sql text)
returns text
language plpgsql
as $$
declare
  outcome text;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
  begin
    execute p_sql;
    outcome := 'OK';
  exception
    when others then
      outcome := sqlstate || ' ' || sqlerrm;
  end;
  execute 'reset role';
  return outcome;
end;
$$;

create function pg_temp.remove(p_caller uuid, p_staff uuid)
returns text
language sql
as $$
  select pg_temp.as_user(
    p_caller, format('select app.delete_staff_member(%L)', p_staff)
  );
$$;

create function pg_temp.delete_staff_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  inventory_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6';
  other_owner uuid := 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1';
  spare_id uuid := 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1';
  owner_staff uuid;
  manager_staff uuid;
  cashier_staff uuid;
  inventory_staff uuid;
  spare_staff uuid;
  refused text;
  result jsonb;
begin
  select id into owner_staff from public.staff where user_id = owner_id;
  select id into manager_staff from public.staff where user_id = manager_id;
  select id into cashier_staff from public.staff where user_id = cashier_id;
  select id into inventory_staff from public.staff where user_id = inventory_id;

  -- Who may call it.
  return next ok(
    pg_temp.remove(manager_id, cashier_staff) like '42501%',
    'a manager cannot delete a team member'
  );
  return next ok(
    pg_temp.remove(cashier_id, manager_staff) like '42501%',
    'a cashier cannot delete a team member'
  );
  return next ok(
    not has_function_privilege(
      'anonymous', 'app.delete_staff_member(uuid)', 'execute'
    ),
    'a guest cannot call it'
  );

  -- Another restaurant's owner finds nobody.
  return next ok(
    pg_temp.remove(other_owner, cashier_staff) like 'P0002%',
    'an owner cannot delete another restaurant''s team member'
  );
  return next ok(
    (select active and archived_at is null
       from public.staff where id = cashier_staff),
    'and that person is unchanged'
  );

  -- The last active owner, then yourself.
  refused := pg_temp.remove(owner_id, owner_staff);
  return next ok(
    refused like '42501%last active owner%',
    'the last active owner cannot be deleted'
  );
  insert into public.staff (restaurant_id, user_id, display_name, role, active)
  values (restaurant, spare_id, 'Second Owner', 'owner', true)
  returning id into spare_staff;
  refused := pg_temp.remove(owner_id, owner_staff);
  return next ok(
    refused like '42501%yourself%',
    'an owner cannot delete themselves, even with another owner'
  );

  -- No history: the row goes.
  insert into public.notifications (restaurant_id, user_id, action, title, body)
  values (restaurant, spare_id, 'test', 'Hello', 'Only an inbox message');
  return next is(
    pg_temp.remove(owner_id, spare_staff), 'OK',
    'a person with no history can be deleted'
  );
  return next ok(
    not exists (select 1 from public.staff where id = spare_staff),
    'their staff row is gone'
  );
  return next lives_ok(
    format('delete from neon_auth."user" where id = %L', spare_id),
    'nothing else points at their login, so it can be removed too'
  );
  return next ok(
    exists (
      select 1 from public.settings_events
      where restaurant_id = restaurant
        and actor_id = owner_id
        and action = 'staff_deleted'
        and before ->> 'display_name' = 'Second Owner'
        and before ->> 'role' = 'owner'
    ),
    'the delete is in the audit log, with the name and role'
  );

  -- History of any kind: archived, and the row stays.
  insert into public.attendance_entries (restaurant_id, user_id, method, business_date)
  values (
    restaurant, cashier_id,
    (enum_range(null::public.attendance_method))[1], current_date
  );
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner_id, 'role', 'authenticated')::text,
    true
  );
  result := app.delete_staff_member(cashier_staff);
  return next is(result ->> 'outcome', 'archived', 'a person with history is archived');
  return next is(
    result ->> 'user_id', cashier_id::text,
    'the login to close comes from the database'
  );
  return next ok(
    (select not active and archived_at is not null and pin_hash is null
       from public.staff where id = cashier_staff),
    'archived: inactive, dated, and the PIN is free again'
  );
  return next ok(
    exists (
      select 1 from public.settings_events
      where restaurant_id = restaurant
        and action = 'staff_archived'
        and before ->> 'display_name' is not null
        and not (before ? 'pin_hash')
    ),
    'the archive is in the audit log, without the PIN'
  );
  return next ok(
    not exists (
      select 1
      from jsonb_array_elements(app.team_directory()) as person
      where person ->> 'id' = cashier_staff::text
    ),
    'an archived person is not on the Team screen'
  );

  -- An archived person cannot come back by any route.
  return next ok(
    pg_temp.remove(owner_id, cashier_staff) like 'P0002%',
    'they cannot be deleted twice'
  );
  return next ok(
    pg_temp.as_user(owner_id, format(
      'select app.update_staff_member(%L, %L, %L, true)',
      cashier_staff, 'Back', 'cashier'
    )) like '42501%',
    'they cannot be reactivated'
  );
  return next ok(
    pg_temp.as_user(owner_id, format(
      'select app.set_staff_pin(%L, %L)', cashier_id, '9753'
    )) like '42501%',
    'they cannot be given a PIN'
  );

  -- Being mentioned in the audit log is history.
  insert into public.settings_events (restaurant_id, actor_id, action)
  values (restaurant, inventory_id, 'logo_changed');
  return next is(
    app.delete_staff_member(inventory_staff) ->> 'outcome', 'archived',
    'a person in the audit log is archived, not deleted'
  );

  return next is(
    pg_temp.as_user(
      owner_id, format('delete from public.staff where id = %L', manager_staff)
    ) like '42501%',
    true,
    'the table itself still refuses deletes from the app'
  );
end;
$$;

select * from pg_temp.delete_staff_checks();

select * from finish();

rollback;
