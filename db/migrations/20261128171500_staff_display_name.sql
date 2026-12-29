-- Add staff.display_name, enforce soft deactivation (no deletes + last-owner guard),
-- allow PINs for every role that can clock in, and return displayName from directory/attendance/report RPCs.

alter table public.staff
  add column display_name text not null default '';

update public.staff as s
set display_name = coalesce(
  nullif(
    initcap(btrim(regexp_replace(split_part(u.email, '@', 1), '[._-]+', ' ', 'g'))),
    ''
  ),
  initcap(s.role::text)
)
from auth.users as u
where u.id = s.user_id
  and btrim(s.display_name) = '';

drop policy if exists tenant_isolation_owner on public.staff;

create policy tenant_isolation_owner_insert on public.staff
for insert
to authenticated
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

create policy tenant_isolation_owner_update on public.staff
for update
to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

revoke delete on table public.staff from authenticated, anon, public;

create or replace function app.guard_staff_last_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.role = 'owner'::public.staff_role
    and old.active
    and (not new.active or new.role <> 'owner'::public.staff_role)
  then
    if not exists (
      select 1
      from public.staff as other
      where other.restaurant_id = old.restaurant_id
        and other.id <> old.id
        and other.role = 'owner'::public.staff_role
        and other.active
    ) then
      raise exception 'Cannot deactivate or demote the last active owner'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function app.guard_staff_last_owner() from public, anon, authenticated, service_role;

drop trigger if exists staff_guard_last_owner on public.staff;
create trigger staff_guard_last_owner
before update on public.staff
for each row execute function app.guard_staff_last_owner();

create or replace function app.set_staff_pin(target_user uuid, pin text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can set a pin' using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    raise exception 'restaurant not found' using errcode = '42501';
  end if;

  if pin is null or pin !~ '^[0-9]{4,6}$' then
    raise exception 'pin must be 4 to 6 digits' using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.staff as other
    where other.restaurant_id = restaurant
      and other.user_id <> target_user
      and other.pin_hash is not null
      and other.pin_hash = extensions.crypt(pin, other.pin_hash)
  ) then
    raise exception 'That PIN is already assigned to another team member'
      using errcode = '23505';
  end if;

  update public.staff
  set pin_hash = extensions.crypt(pin, extensions.gen_salt('bf'))
  where user_id = target_user
    and restaurant_id = restaurant;

  if not found then
    raise exception 'staff member not found' using errcode = 'P0002';
  end if;
end;
$$;

create or replace function app.team_directory()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can read the team directory'
      using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'id', member.id,
        'userId', member.user_id,
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'email', coalesce(account.email, ''),
        'role', member.role,
        'active', member.active,
        'lastSignInAt', account.last_sign_in_at,
        'hasPin', member.pin_hash is not null
      )
      order by member.active desc, member.role, member.display_name, account.email
    )
    from public.staff as member
    join auth.users as account on account.id = member.user_id
    where member.restaurant_id = restaurant
  ), '[]'::jsonb);
end;
$$;

create or replace function app.create_staff_member(
  p_user_id uuid,
  p_display_name text,
  p_role public.staff_role,
  p_pin text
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

  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    raise exception 'PIN must be 4 to 6 digits' using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.staff as other
    where other.restaurant_id = restaurant
      and other.pin_hash is not null
      and other.pin_hash = extensions.crypt(p_pin, other.pin_hash)
  ) then
    raise exception 'That PIN is already assigned to another team member'
      using errcode = '23505';
  end if;

  insert into public.staff (
    restaurant_id, user_id, display_name, role, pin_hash, active
  )
  values (
    restaurant,
    p_user_id,
    clean_name,
    p_role,
    extensions.crypt(p_pin, extensions.gen_salt('bf')),
    true
  )
  returning id into saved_id;

  return saved_id;
end;
$$;

create or replace function app.update_staff_member(
  p_staff_id uuid,
  p_display_name text,
  p_role public.staff_role,
  p_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
  clean_name text;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can update staff' using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    raise exception 'restaurant not found' using errcode = '42501';
  end if;

  clean_name := nullif(left(btrim(coalesce(p_display_name, '')), 80), '');
  if clean_name is null then
    raise exception 'Enter a name' using errcode = '23514';
  end if;

  update public.staff
  set
    display_name = clean_name,
    role = p_role,
    active = p_active
  where id = p_staff_id
    and restaurant_id = restaurant;

  if not found then
    raise exception 'staff member not found' using errcode = 'P0002';
  end if;
end;
$$;

create or replace function app.attendance_month(p_year integer, p_month integer)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  month_start date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_year is null or p_month is null or p_month < 1 or p_month > 12 then
    raise exception 'Enter a month' using errcode = '23514';
  end if;
  month_start := make_date(p_year, p_month, 1);
  return jsonb_build_object(
    'year', p_year,
    'month', p_month,
    'people', coalesce((
      select jsonb_agg(jsonb_build_object(
        'userId', summary.user_id,
        'displayName', summary.display_name,
        'role', summary.role,
        'punches', summary.punches,
        'minutes', summary.minutes
      ) order by summary.display_name, summary.role)
      from (
        select
          entry.user_id,
          coalesce(nullif(btrim(staff_row.display_name), ''), initcap(staff_row.role::text)) as display_name,
          staff_row.role::text as role,
          count(*)::integer as punches,
          coalesce(sum(
            extract(epoch from (coalesce(entry.clock_out_at, pg_catalog.now()) - entry.clock_in_at)) / 60
          ), 0)::integer as minutes
        from public.attendance_entries as entry
        join public.staff as staff_row on staff_row.user_id = entry.user_id
        where entry.restaurant_id = actor.restaurant_id
          and entry.business_date >= month_start
          and entry.business_date < (month_start + interval '1 month')::date
        group by entry.user_id, staff_row.display_name, staff_row.role
      ) as summary
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.attendance_desk()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  settings public.attendance_settings%rowtype;
  today date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  today := app.restaurant_today(actor.restaurant_id);
  select * into settings
  from public.attendance_settings
  where restaurant_id = actor.restaurant_id;
  return jsonb_build_object(
    'ipRequired', coalesce(cardinality(settings.allowed_cidrs) > 0, false),
    'locationRequired', settings.radius_metres is not null,
    'canCorrect', actor.role in ('owner', 'manager'),
    'entries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', entry.id,
        'userId', entry.user_id,
        'displayName', coalesce(
          nullif(btrim(staff_row.display_name), ''),
          initcap(staff_row.role::text)
        ),
        'role', staff_row.role,
        'method', entry.method,
        'clockInAt', entry.clock_in_at,
        'clockOutAt', entry.clock_out_at,
        'businessDate', entry.business_date
      ) order by entry.clock_in_at desc)
      from public.attendance_entries as entry
      join public.staff as staff_row on staff_row.user_id = entry.user_id
      where entry.restaurant_id = actor.restaurant_id
        and entry.business_date >= today - 31
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.report_directory()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  return jsonb_build_object(
    'terminals', coalesce((
      select jsonb_agg(jsonb_build_object('id', terminal.id, 'name', terminal.name) order by terminal.name)
      from public.terminals as terminal
      where terminal.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'staff', coalesce((
      select jsonb_agg(jsonb_build_object(
        'userId', member.user_id,
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'role', member.role,
        'email', account.email
      ) order by coalesce(nullif(btrim(member.display_name), ''), initcap(member.role::text)), account.email)
      from public.staff as member
      join auth.users as account on account.id = member.user_id
      where member.restaurant_id = actor.restaurant_id
        and member.active
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.set_staff_pin(uuid, text) from public, anon;
revoke all on function app.team_directory() from public, anon;
revoke all on function app.create_staff_member(uuid, text, public.staff_role, text) from public, anon;
revoke all on function app.update_staff_member(uuid, text, public.staff_role, boolean) from public, anon;
revoke all on function app.attendance_month(integer, integer) from public, anon;
revoke all on function app.attendance_desk() from public, anon;
revoke all on function app.report_directory() from public, anon;

grant execute on function app.set_staff_pin(uuid, text) to authenticated, service_role;
grant execute on function app.team_directory() to authenticated, service_role;
grant execute on function app.create_staff_member(uuid, text, public.staff_role, text) to authenticated, service_role;
grant execute on function app.update_staff_member(uuid, text, public.staff_role, boolean) to authenticated, service_role;
grant execute on function app.attendance_month(integer, integer) to authenticated, service_role;
grant execute on function app.attendance_desk() to authenticated, service_role;
grant execute on function app.report_directory() to authenticated, service_role;

notify pgrst, 'reload schema';
