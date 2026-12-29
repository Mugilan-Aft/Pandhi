-- People sign in with email and password only. The 4 to 6 digit PIN goes away.
--
-- A new person needs no PIN. The owner's screens ask for the owner's password,
-- which Neon Auth checks; the limit on wrong ones is kept here. Nothing is
-- removed: staff.pin_hash stays, and a till that still sends a PIN works.

create or replace function app.create_staff_member(
  p_user_id uuid,
  p_display_name text,
  p_role public.staff_role,
  p_pin text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
  clean_name text;
  saved_id uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can add staff' using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    raise exception 'restaurant not found' using errcode = '42501';
  end if;

  clean_name := nullif(left(btrim(coalesce(p_display_name, '')), 80), '');
  if clean_name is null then
    raise exception 'Enter a name' using errcode = '23514';
  end if;

  -- p_pin comes only from older tills. It is not stored.
  insert into public.staff (restaurant_id, user_id, display_name, role, active)
  values (restaurant, p_user_id, clean_name, p_role, true)
  returning id into saved_id;

  return saved_id;
end;
$$;

-- Counts wrong passwords for the owner's screens: 5 in 10 minutes, with the
-- wrong PINs of older tills. Called with p_ok null it only asks; with true or
-- false it notes the answer Neon Auth gave. Only the app's own server may
-- call it: a browser could note a success for itself.
create function app.password_check(p_user_id uuid, p_ok boolean default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
  failures integer;
begin
  select restaurant_id into restaurant
  from public.staff
  where user_id = p_user_id and active;
  if restaurant is null then
    return false;
  end if;
  if p_ok is not null then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, p_user_id, p_ok);
  end if;
  select count(*) into failures
  from app.pin_attempts
  where restaurant_id = restaurant
    and caller_user_id = p_user_id
    and succeeded = false
    and created_at > pg_catalog.now() - interval '10 minutes';
  return failures < 5;
end;
$$;

revoke all on function app.password_check(uuid, boolean)
  from public, anonymous, authenticated;
