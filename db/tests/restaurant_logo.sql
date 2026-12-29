begin;

select no_plan();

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
      outcome := sqlstate;
  end;
  execute 'reset role';
  return outcome;
end;
$$;

create function pg_temp.restaurant_logo_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  other uuid := '22222222-2222-4222-8222-222222222222';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  good_path text := '11111111-1111-4111-8111-111111111111/logo-1796241897699.png';
  next_path text := '11111111-1111-4111-8111-111111111111/logo-1796241999999.webp';
begin
  return next is(
    (select print_logo from public.restaurants where id = restaurant),
    false,
    'printing the logo on bills is off by default'
  );

  -- Only the owner sets the logo.
  return next is(
    pg_temp.as_user(cashier, format(
      'select app.save_restaurant_logo(%L)', good_path
    )),
    '42501',
    'a cashier cannot set the logo'
  );
  return next is(
    pg_temp.as_user(manager_id, format(
      'select app.save_restaurant_logo(%L)', good_path
    )),
    '42501',
    'a manager cannot set the logo'
  );

  -- Only an upload for this restaurant is accepted.
  return next is(
    pg_temp.as_user(owner_id, format(
      'select app.save_restaurant_logo(%L)',
      '22222222-2222-4222-8222-222222222222/logo-1796241897699.png'
    )),
    '23514',
    'another restaurant''s file is refused'
  );
  return next is(
    pg_temp.as_user(owner_id,
      'select app.save_restaurant_logo(''https://example.test/x.svg'')'
    ),
    '23514',
    'an outside address or SVG is refused'
  );

  return next is(
    pg_temp.as_user(owner_id, format(
      'select app.save_restaurant_logo(%L)', good_path
    )),
    'OK',
    'the owner sets the logo'
  );
  return next is(
    (select logo_path from public.restaurants where id = restaurant),
    good_path,
    'the logo path is stored'
  );

  return next is(
    pg_temp.as_user(owner_id, format(
      'select app.save_restaurant_logo(%L)', next_path
    )),
    'OK',
    'the owner replaces the logo'
  );
  return next is(
    (
      select (after->>'logo_path') || ' after ' || (before->>'logo_path')
      from public.settings_events
      where restaurant_id = restaurant
        and action = 'logo_changed'
        and after->>'logo_path' = next_path
    ),
    next_path || ' after ' || good_path,
    'each change is recorded with the old and new path'
  );

  return next is(
    pg_temp.as_user(owner_id, 'select app.save_restaurant_logo(null)'),
    'OK',
    'the owner removes the logo'
  );
  return next ok(
    (select logo_path is null from public.restaurants where id = restaurant),
    'no logo is stored after removing it'
  );
  return next ok(
    exists (
      select 1 from public.settings_events
      where restaurant_id = restaurant and action = 'logo_removed'
    ),
    'the removal is recorded'
  );

  -- Writes to the restaurant row stay owner-only.
  return next is(
    pg_temp.as_user(cashier, format(
      'update public.restaurants set logo_path = %L where id = %L',
      good_path, restaurant
    )),
    'OK',
    'a cashier update runs but RLS hides the row'
  );
  return next ok(
    (select logo_path is null from public.restaurants where id = restaurant),
    'a cashier cannot change the logo directly'
  );
  return next is(
    pg_temp.as_user(cashier, format(
      'delete from public.restaurants where id = %L', restaurant
    )),
    '42501',
    'a cashier cannot delete the restaurant'
  );
  return next is(
    pg_temp.as_user(owner_id, format(
      'update public.restaurants set bill_footer = %L where id = %L',
      'Thank you', restaurant
    )),
    'OK',
    'the owner can still update the restaurant'
  );
  return next is(
    (select bill_footer from public.restaurants where id = restaurant),
    'Thank you',
    'and the owner''s change is saved'
  );
  return next is(
    pg_temp.as_user(cashier,
      'insert into public.settings_events (restaurant_id, action) values (''11111111-1111-4111-8111-111111111111'', ''logo_changed'')'
    ),
    '42501',
    'nobody writes settings events directly'
  );

  -- The print switch saves with the profile and is recorded.
  return next is(
    pg_temp.as_user(owner_id,
      'select app.save_restaurant_profile(''Annamithra'', null, null, null, null, null, null, true)'
    ),
    'OK',
    'the owner turns on printing the logo'
  );
  return next is(
    (select print_logo from public.restaurants where id = restaurant),
    true,
    'printing the logo is on'
  );
  return next is(
    pg_temp.as_user(owner_id,
      'select app.save_restaurant_profile(''Annamithra'', null, null, null, null, null, null)'
    ),
    'OK',
    'a save without the switch still works'
  );
  return next is(
    (select print_logo from public.restaurants where id = restaurant),
    true,
    'and leaves printing the logo as it was'
  );
  return next ok(
    exists (
      select 1 from public.settings_events
      where restaurant_id = restaurant and action = 'print_logo_changed'
    ),
    'turning printing on is recorded'
  );

  -- Each restaurant sees only its own events.
  insert into public.settings_events (restaurant_id, action)
  values (other, 'logo_removed');
  return next is(
    pg_temp.as_user(owner_id,
      'do $q$ begin if exists (select 1 from public.settings_events where restaurant_id = ''22222222-2222-4222-8222-222222222222'') then raise exception ''leak''; end if; end $q$'
    ),
    'OK',
    'an owner cannot read another restaurant''s events'
  );
  return next is(
    pg_temp.as_user(cashier,
      'do $q$ begin if exists (select 1 from public.settings_events) then raise exception ''seen''; end if; end $q$'
    ),
    'OK',
    'a cashier does not see settings events'
  );
end;
$$;

select * from pg_temp.restaurant_logo_checks();

select * from finish();

rollback;
