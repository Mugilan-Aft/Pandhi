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

create function pg_temp.pin_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  attempt integer;
begin
  -- The seed gives the owner 1111 and the manager 2222.
  perform pg_temp.act_as(owner_id);
  return next is(app.confirm_own_pin('1111')->>'status', 'ok', 'your own PIN is accepted');
  return next is(
    app.confirm_own_pin('2222')->>'status', 'denied',
    'another person''s PIN is not yours'
  );
  return next is(app.confirm_own_pin('12')->>'status', 'denied', 'a short PIN is refused');
  return next is(app.confirm_own_pin(null)->>'status', 'denied', 'no PIN is refused');
  for attempt in 1..2 loop
    perform app.confirm_own_pin('9999');
  end loop;
  return next is(
    app.confirm_own_pin('1111')->>'status', 'limited',
    'after 5 wrong PINs even the right one has to wait'
  );
  execute 'reset role';
  return next is(
    (select count(*) from app.pin_attempts
     where caller_user_id = owner_id and not succeeded),
    5::bigint,
    'wrong PINs are counted, not rolled back'
  );

  update public.staff set pin_hash = null where user_id = manager;
  perform pg_temp.act_as(manager);
  return next is(
    app.confirm_own_pin('2222')->>'status', 'no_pin',
    'a person without a PIN is told so'
  );
  execute 'reset role';
  return next ok(
    not has_function_privilege('anonymous', 'app.confirm_own_pin(text)', 'execute'),
    'guests cannot try PINs'
  );
end;
$$;

select * from pg_temp.pin_checks();

select * from finish();

rollback;
