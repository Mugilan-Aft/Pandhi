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

create function pg_temp.people_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  first_user uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaf01';
  second_user uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaf02';
  outcome text;
  attempt integer;
begin
  insert into neon_auth."user" (id, name, email, "emailVerified", "createdAt", "updatedAt")
  values
    (first_user, 'First', 'first.nopin@example.test', true, now(), now()),
    (second_user, 'Second', 'second.nopin@example.test', true, now(), now());

  perform pg_temp.act_as(owner_id);
  perform app.create_staff_member(first_user, 'First', 'cashier');
  perform app.create_staff_member(second_user, 'Second', 'cashier', '1111');
  execute 'reset role';
  return next is(
    (select count(*) from public.staff
     where user_id in (first_user, second_user) and active and pin_hash is null),
    2::bigint,
    'people are added without a PIN, also by a till that still sends one'
  );

  perform pg_temp.act_as(manager);
  begin
    perform app.create_staff_member(first_user, 'Third', 'cashier');
    outcome := 'OK';
  exception when others then
    outcome := sqlstate;
  end;
  return next is(outcome, '42501', 'only the owner adds people');
  begin
    perform app.password_check(manager, true);
    outcome := 'OK';
  exception when others then
    outcome := sqlstate;
  end;
  return next is(outcome, '42501', 'a browser cannot note a password as right');
  execute 'reset role';

  return next ok(app.password_check(owner_id), 'the owner may try a password');
  for attempt in 1..4 loop
    perform app.password_check(owner_id, false);
  end loop;
  return next ok(app.password_check(owner_id), 'also after 4 wrong ones');
  return next ok(not app.password_check(owner_id, false), 'the 5th wrong one is the last');
  return next ok(not app.password_check(owner_id), 'then even the right one has to wait');
  return next ok(app.password_check(manager), 'another person is not affected');
  return next ok(not app.password_check(gen_random_uuid()), 'a stranger may not try');
end;
$$;

select * from pg_temp.people_checks();

select * from finish();

rollback;
