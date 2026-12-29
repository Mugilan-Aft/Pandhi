-- Owner is the only role that can write staff rows.
-- Cashier PIN checks stay in app so the hash is never selected by the client.

drop policy tenant_isolation on public.staff;

create policy tenant_isolation on public.staff
for select
to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy tenant_isolation_owner on public.staff
for all
to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

create table app.pin_attempts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  caller_user_id uuid not null,
  succeeded boolean not null,
  created_at timestamptz not null default now()
);

create index pin_attempts_restaurant_id_caller_idx
  on app.pin_attempts (restaurant_id, caller_user_id, created_at);

alter table app.pin_attempts enable row level security;
alter table app.pin_attempts force row level security;

revoke all on table app.pin_attempts from public, anon, authenticated, service_role;

create or replace function app.match_cashier_pin(pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid;
  restaurant uuid;
  failures integer;
  matched uuid;
begin
  caller := (select auth.uid());
  restaurant := (select app.current_restaurant_id());

  if caller is null or restaurant is null then
    return jsonb_build_object('status', 'denied');
  end if;

  select count(*)
  into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = restaurant
    and attempt.caller_user_id = caller
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';

  if failures >= 5 then
    return jsonb_build_object('status', 'limited');
  end if;

  if pin is null or pin !~ '^[0-9]{4,6}$' then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, caller, false);
    return jsonb_build_object('status', 'denied');
  end if;

  select s.user_id
  into matched
  from public.staff as s
  where s.restaurant_id = restaurant
    and s.role = 'cashier'
    and s.active
    and s.pin_hash is not null
    and s.pin_hash = extensions.crypt(pin, s.pin_hash)
  limit 1;

  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (restaurant, caller, matched is not null);

  if matched is null then
    return jsonb_build_object('status', 'denied');
  end if;

  return jsonb_build_object('status', 'ok', 'user_id', matched);
end;
$$;

create or replace function app.set_staff_pin(target_user uuid, pin text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can set a pin';
  end if;

  if pin is null or pin !~ '^[0-9]{4,6}$' then
    raise exception 'pin must be 4 to 6 digits';
  end if;

  update public.staff
  set pin_hash = extensions.crypt(pin, extensions.gen_salt('bf'))
  where user_id = target_user
    and restaurant_id = (select app.current_restaurant_id())
    and role = 'cashier';

  if not found then
    raise exception 'cashier not found';
  end if;
end;
$$;

revoke all on function app.match_cashier_pin(text) from public;
revoke all on function app.set_staff_pin(uuid, text) from public;
grant execute on function app.match_cashier_pin(text) to authenticated;
grant execute on function app.set_staff_pin(uuid, text) to authenticated;
