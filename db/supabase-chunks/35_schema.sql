CREATE OR REPLACE FUNCTION app.team_directory()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        'lastSignInAt', (select max(sess.created_at) from auth.sessions as sess where sess.user_id = account.id),
        'hasPin', member.pin_hash is not null
      )
      order by member.active desc, member.role, member.display_name, account.email
    )
    from public.staff as member
    join auth.users as account on account.id = member.user_id
    where member.restaurant_id = restaurant
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION app.report_directory()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION app.attendance_desk()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  settings public.attendance_settings%rowtype;
  restaurant public.restaurants%rowtype;
  today date;
  start_min integer;
  late_cutoff timestamptz;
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
  select * into restaurant
  from public.restaurants
  where id = actor.restaurant_id;
  select * into settings
  from public.attendance_settings
  where restaurant_id = actor.restaurant_id;
  start_min := coalesce(settings.shift_start_minute, 570);
  late_cutoff := (
    (today::timestamp + pg_catalog.make_interval(mins => start_min))
    at time zone coalesce(restaurant.timezone, 'Asia/Kolkata')
  );

  return jsonb_build_object(
    'today', today::text,
    'ipRequired', coalesce(cardinality(settings.allowed_cidrs) > 0, false),
    'locationRequired', settings.radius_metres is not null,
    'canCorrect', actor.role in ('owner', 'manager'),
    'settings', jsonb_build_object(
      'networks', coalesce(pg_catalog.array_to_string(settings.allowed_cidrs, ', '), ''),
      'latitude', settings.latitude,
      'longitude', settings.longitude,
      'radiusMetres', settings.radius_metres,
      'shiftStartMinute', start_min
    ),
    'staff', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'userId', person.user_id,
          'displayName', coalesce(
            nullif(btrim(person.display_name), ''),
            nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
            initcap(person.role::text)
          ),
          'role', person.role,
          'status', case
            when open_punch.id is not null then 'clocked_in'
            when today_punch.last_out_at is not null then 'clocked_out'
            else 'not_in'
          end,
          'todayInAt', coalesce(today_punch.first_in_at, open_punch.clock_in_at),
          'todayOutAt', today_punch.last_out_at,
          'isLate', coalesce(today_punch.first_in_at, open_punch.clock_in_at) > late_cutoff
        )
        order by coalesce(
          nullif(btrim(person.display_name), ''),
          nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
          initcap(person.role::text)
        )
      )
      from public.staff as person
      left join auth.users as usr on usr.id = person.user_id
      left join lateral (
        select entry.id, entry.clock_in_at
        from public.attendance_entries as entry
        where entry.restaurant_id = actor.restaurant_id
          and entry.user_id = person.user_id
          and entry.clock_out_at is null
        limit 1
      ) as open_punch on true
      left join lateral (
        select
          min(entry.clock_in_at) as first_in_at,
          max(entry.clock_out_at) as last_out_at
        from public.attendance_entries as entry
        where entry.restaurant_id = actor.restaurant_id
          and entry.user_id = person.user_id
          and entry.business_date = today
      ) as today_punch on true
      where person.restaurant_id = actor.restaurant_id
        and person.active
    ), '[]'::jsonb),
    'entries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', entry.id,
        'userId', entry.user_id,
        'displayName', coalesce(
          nullif(btrim(staff_row.display_name), ''),
          nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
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
      left join auth.users as usr on usr.id = entry.user_id
      where entry.restaurant_id = actor.restaurant_id
        and entry.business_date >= today - 31
    ), '[]'::jsonb)
  );
end;
$function$;

-- >>> 20261203100000_live_ticks.sql
-- Live update signals for Neon Realtime.
--
-- The staff screens only need to know "something changed, reload": the floor
-- (tables, bills, reservations), the kitchen (KOTs), the service desk
-- (requests, customer orders) and each user's notifications. Neon Realtime
-- cannot read tables with row-level security, so these screens subscribe to a
-- small counter table instead of the business tables.
--
-- Protection: live_ticks holds no business data (a restaurant id, a topic, a
-- user id for notices, and a counter). RLS stays off because Realtime rejects
-- RLS tables, and every privilege is revoked from the API roles, so the Data
-- API cannot read or write it. Only sealed queries made on the server, after
-- the staff session is checked, read it.

create table public.live_ticks (
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  topic text not null check (topic in ('floor', 'kitchen', 'service', 'notices')),
  -- The user id for 'notices'; the nil uuid for restaurant-wide topics.
  scope uuid not null default '00000000-0000-0000-0000-000000000000',
  version bigint not null default 0,
  primary key (restaurant_id, topic, scope)
);

alter table public.live_ticks enable row level security;
revoke all on table public.live_ticks from public;
revoke all on table public.live_ticks from anon;
grant select on table public.live_ticks to authenticated;

create policy "live_ticks_select_staff" on public.live_ticks
  for select to authenticated
  using (
    exists (
      select 1 from public.staff as s
      where s.user_id = (select auth.uid())
        and s.restaurant_id = live_ticks.restaurant_id
        and s.active
    )
  );

alter publication supabase_realtime add table public.live_ticks;

comment on table public.live_ticks is
  'Change counters streamed via Supabase Realtime.';

-- Bumps the topic's counter at commit. Deferred, so the counter row is locked
-- only while the transaction commits and never ahead of business rows.
create or replace function app.bump_live_tick()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  changed record;
  tick_topic text := tg_argv[0];
  target_scope uuid := '00000000-0000-0000-0000-000000000000';
begin
  if tg_op = 'DELETE' then
    changed := old;
  else
    changed := new;
  end if;

  -- A cascade from a deleted restaurant leaves nothing to signal.
  if tg_op = 'DELETE' and not exists (
    select 1 from public.restaurants where id = changed.restaurant_id
  ) then
    return null;
  end if;

  if tick_topic = 'notices' then
    target_scope := changed.user_id;
    if target_scope is null then
      return null;
    end if;
  end if;

  insert into public.live_ticks as tick (restaurant_id, topic, scope, version)
  values (changed.restaurant_id, tick_topic, target_scope, 1)
  on conflict (restaurant_id, topic, scope)
  do update set version = tick.version + 1;

  return null;
end;
$$;

revoke all on function app.bump_live_tick() from public;

create constraint trigger live_tick_floor
  after insert or update or delete on public.dining_tables
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_floor
  after insert or update or delete on public.bills
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_floor
  after insert or update or delete on public.reservations
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_kitchen
  after insert or update or delete on public.kots
  deferrable initially deferred
  for each row execute function app.bump_live_tick('kitchen');

create constraint trigger live_tick_kitchen
  after insert or update or delete on public.kot_items
  deferrable initially deferred
  for each row execute function app.bump_live_tick('kitchen');

create constraint trigger live_tick_service
  after insert or update or delete on public.service_requests
  deferrable initially deferred
  for each row execute function app.bump_live_tick('service');

create constraint trigger live_tick_service
  after insert or update or delete on public.customer_orders
  deferrable initially deferred
  for each row execute function app.bump_live_tick('service');

create constraint trigger live_tick_notices
  after insert or update or delete on public.notifications
  deferrable initially deferred
  for each row execute function app.bump_live_tick('notices');

-- >>> 20261203110000_bill_lines_pre_tax_not_null.sql
-- bill_lines.pre_tax_paise is generated from three NOT NULL columns
-- ((line_total_paise - tax_paise) + line_discount_paise), so it is never
-- null. Declare it, so the generated TypeScript types say so too (they were
-- hand-edited to `number` while type generation needed Docker).
alter table public.bill_lines alter column pre_tax_paise set not null;

-- >>> 20261204100000_restaurant_logo.sql
-- Shop logo: owners upload a logo (stored in Object Storage, the path kept
-- in restaurants.logo_path) and choose whether it prints on bills. Logo and
-- print changes are recorded in settings_events, shown in the Audit log.

alter table public.restaurants
  add column if not exists print_logo boolean not null default false;

comment on column public.restaurants.print_logo is
  'Print the shop logo at the top of the 80 mm bill. Off by default: thermal printers print images slowly.';

-- Only the owner changes the restaurant row. Until now one policy let
-- every staff role insert, update or delete it directly through the Data
-- API; reads stay open to all staff of the restaurant. Owner changes go
-- through the SECURITY DEFINER settings functions.
drop policy tenant_isolation on public.restaurants;

create policy tenant_read on public.restaurants
for select to authenticated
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

create policy owner_update on public.restaurants
for update to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

revoke insert, delete, truncate on public.restaurants from authenticated;

-- Changes to restaurant settings that are not about a bill or a table.
create table public.settings_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  actor_id uuid references auth.users (id) on delete set null,
  action text not null
    check (action in ('logo_changed', 'logo_removed', 'print_logo_changed')),
  before jsonb,
  after jsonb,
  at timestamptz not null default now()
);

create index settings_events_restaurant_at_idx
  on public.settings_events (restaurant_id, at desc);

alter table public.settings_events enable row level security;

-- Owners and managers read their own restaurant's events. Nobody writes
-- them directly: only the SECURITY DEFINER functions below insert.
create policy tenant_read on public.settings_events
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);

revoke all on public.settings_events from public, anon, authenticated;
grant select on public.settings_events to authenticated;

-- Sets or clears the logo. Owner only. The path must be an upload for this
-- restaurant ({restaurant_id}/logo-{timestamp}.{png|jpg|webp}). Returns the
-- previous path so the caller can delete the old file.
create or replace function app.save_restaurant_logo(p_logo_path text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  previous text;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if p_logo_path is not null
    and p_logo_path !~ ('^' || actor.restaurant_id::text || '/logo-[0-9]{10,16}\.(png|jpg|webp)$')
  then
    raise exception 'That is not a logo upload for this restaurant'
      using errcode = '23514';
  end if;

  select logo_path into previous
  from public.restaurants
  where id = actor.restaurant_id
  for update;

  update public.restaurants
  set logo_path = p_logo_path
  where id = actor.restaurant_id;

  if previous is distinct from p_logo_path then
    insert into public.settings_events (restaurant_id, actor_id, action, before, after)
    values (
      actor.restaurant_id,
      actor.user_id,
      case when p_logo_path is null then 'logo_removed' else 'logo_changed' end,
      jsonb_build_object('logo_path', previous),
      jsonb_build_object('logo_path', p_logo_path)
    );
  end if;

  return jsonb_build_object('logo_path', p_logo_path, 'previous', previous);
end;
$$;

revoke all on function app.save_restaurant_logo(text) from public, anon;
grant execute on function app.save_restaurant_logo(text) to authenticated;

-- The profile save also sets "Print logo on bill" (null leaves it as is).
drop function app.save_restaurant_profile(text, text, text, text, text, text, text);

CREATE FUNCTION app.save_restaurant_profile(p_name text, p_legal_name text, p_address text, p_phone text, p_gstin text, p_fssai text, p_bill_footer text, p_print_logo boolean DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  clean_name text := nullif(btrim(coalesce(p_name, '')), '');
  clean_legal text := nullif(btrim(coalesce(p_legal_name, '')), '');
  clean_address text := nullif(btrim(coalesce(p_address, '')), '');
  -- Spaces and hyphens are ignored: '+91 98765-43210' is fine.
  clean_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[[:space:]-]', '', 'g'), '');
  clean_gstin text := nullif(upper(regexp_replace(coalesce(p_gstin, ''), '\s', '', 'g')), '');
  clean_fssai text := nullif(regexp_replace(coalesce(p_fssai, ''), '\s', '', 'g'), '');
  clean_footer text := nullif(btrim(coalesce(p_bill_footer, '')), '');
  saved public.restaurants%rowtype;
  was_printing boolean;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if clean_name is null or char_length(clean_name) > 80 then
    raise exception 'Enter the restaurant name (up to 80 characters)'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_legal, '')) > 120 then
    raise exception 'The legal name is too long' using errcode = '23514';
  end if;
  if char_length(coalesce(clean_address, '')) > 240 then
    raise exception 'The address is too long' using errcode = '23514';
  end if;
  -- An Indian 10-digit mobile number, optionally prefixed +91. Stored as
  -- the 10 digits.
  if clean_phone is not null and clean_phone !~ '^(\+91)?[6-9][0-9]{9}$' then
    raise exception 'Enter a 10-digit Indian mobile number' using errcode = '23514';
  end if;
  clean_phone := right(clean_phone, 10);
  -- 2-digit state code, 10-character PAN, entity number, Z, check character.
  if clean_gstin is not null
    and clean_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'
  then
    raise exception 'Enter a valid 15-character GSTIN' using errcode = '23514';
  end if;
  if clean_fssai is not null and clean_fssai !~ '^[0-9]{14}$' then
    raise exception 'Enter a valid 14-digit FSSAI licence number'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_footer, '')) > 160 then
    raise exception 'The bill footer is too long' using errcode = '23514';
  end if;

  select print_logo into was_printing
  from public.restaurants
  where id = actor.restaurant_id;

  update public.restaurants
  set
    print_logo = coalesce(p_print_logo, print_logo),
    name = clean_name,
    legal_name = clean_legal,
    address = clean_address,
    phone = clean_phone,
    gstin = clean_gstin,
    fssai_no = clean_fssai,
    bill_footer = clean_footer
  where id = actor.restaurant_id
  returning * into saved;

  if saved.print_logo is distinct from was_printing then
    insert into public.settings_events (restaurant_id, actor_id, action, before, after)
    values (
      actor.restaurant_id,
      actor.user_id,
      'print_logo_changed',
      jsonb_build_object('print_logo', was_printing),
      jsonb_build_object('print_logo', saved.print_logo)
    );
  end if;

  return jsonb_build_object(
    'print_logo', saved.print_logo,
    'name', saved.name,
    'legal_name', saved.legal_name,
    'address', saved.address,
    'phone', saved.phone,
    'gstin', saved.gstin,
    'fssai', saved.fssai_no,
    'bill_footer', saved.bill_footer
  );
end;
$function$;

revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text, boolean) from public, anon;
grant execute on function app.save_restaurant_profile(text, text, text, text, text, text, text, boolean) to authenticated;

-- >>> 20261205100000_bill_service_area.sql
-- Non-AC without a Non-AC room. A dine-in bill records where the guest
-- sits: "ac" (at an AC table) or "non_ac" (no table; counter service). Non-AC
-- no longer needs a counter floor to exist: it is chosen at checkout like
-- Takeaway. Receipts, kitchen slips, the KDS and reports print "Non-AC".

alter table public.bills
  add column if not exists service_area text
    check (service_area in ('ac', 'non_ac'));

comment on column public.bills.service_area is
  'Dine-in only: ac (AC room, at a table) or non_ac (no table). Null for takeaway and older bills without the information.';

-- Existing dine-in bills: a table means AC; a counter room means Non-AC.
do $backfill$
declare
  previous text := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
begin
  update public.bills as bill
  set service_area = case
    when bill.table_id is not null then 'ac'
    else 'non_ac'
  end
  where bill.order_type = 'dine_in'
    and bill.service_area is null
    and (
      bill.table_id is not null
      or exists (
        select 1 from public.floors as room
        where room.id = bill.floor_id and room.service_mode = 'counter'
      )
    );
  perform app.restore_bill_write(previous);
end;
$backfill$;

drop function app.place_register(uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text, uuid);
drop function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid);

CREATE FUNCTION app.place_order(p_table_id uuid, p_order_type order_type, p_lines jsonb, p_customer_id uuid, p_terminal_id uuid, p_discount_ids uuid[], p_floor_id uuid DEFAULT NULL::uuid, p_service_area text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  composed jsonb;
  line jsonb;
  bill_id uuid;
  bill_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
  split_bills jsonb;
  room public.floors%rowtype;
  table_floor uuid;
  area text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_table_id is not null then
    select floor_id into table_floor
    from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id;
    if not found then
      raise exception 'Table was not found' using errcode = 'P0002';
    end if;
  end if;

  -- The room: given, or the table's. A Non-AC (counter) room seats guests
  -- without tables; an AC (table) room needs one for dine-in.
  if p_floor_id is not null then
    select * into room
    from public.floors
    where id = p_floor_id and restaurant_id = actor.restaurant_id;
    if not found then
      raise exception 'Room was not found' using errcode = 'P0002';
    end if;
    if p_table_id is not null and table_floor is distinct from room.id then
      raise exception 'That table is in another room' using errcode = '23514';
    end if;
  elsif table_floor is not null then
    select * into room from public.floors where id = table_floor;
  end if;

  if p_service_area is not null and p_service_area not in ('ac', 'non_ac') then
    raise exception 'Unknown service area' using errcode = '22023';
  end if;
  if (room.service_mode = 'counter' or p_service_area = 'non_ac')
    and p_table_id is not null
  then
    raise exception 'Non-AC bills have no table' using errcode = '23514';
  end if;
  -- Dine-in in the AC room needs a table. Non-AC needs neither a room nor
  -- a table: it is chosen at checkout like Takeaway.
  if p_order_type = 'dine_in'
    and p_table_id is null
    and room.service_mode is distinct from 'counter'
    and p_service_area is distinct from 'non_ac'
  then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  area := case
    when p_order_type <> 'dine_in' then null
    when p_table_id is not null then 'ac'
    when room.service_mode = 'counter' or p_service_area = 'non_ac' then 'non_ac'
  end;
  if p_customer_id is not null and not exists (
    select 1 from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  if actor.role = 'captain' and coalesce(cardinality(p_discount_ids), 0) > 0 then
    raise exception 'A captain cannot discount' using errcode = '42501';
  end if;
  if actor.role = 'captain' then
    p_discount_ids := '{}'::uuid[];
  else
    p_discount_ids := app.membership_discount_ids(
      actor.restaurant_id,
      p_customer_id,
      p_discount_ids
    );
  end if;

  split_bills := app.place_counter_order(
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids
  );
  if split_bills is not null then
    if room.id is not null or area is not null then
      previous := app.with_bill_write(
        pg_catalog.current_setting('app.bill_write', true)
      );
      update public.bills
      set floor_id = room.id, service_area = area
      where restaurant_id = actor.restaurant_id
        and id in (
          select (entry->>'id')::uuid
          from jsonb_array_elements(
            coalesce(split_bills->'bills', '[]'::jsonb)
          ) as entry
        );
      perform app.restore_bill_write(previous);
    end if;
    return split_bills;
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines, room.id),
    p_discount_ids
  );
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(actor.restaurant_id, p_terminal_id, opened_at);

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bills (
    restaurant_id,
    bill_no,
    fy,
    order_type,
    table_id,
    floor_id,
    service_area,
    customer_id,
    status,
    subtotal_paise,
    discount_paise,
    tax_breakup,
    round_off_paise,
    total_paise,
    terminal_id,
    business_date,
    discount_rule_ids,
    created_by
  )
  values (
    actor.restaurant_id,
    bill_no,
    year_label,
    p_order_type,
    p_table_id,
    room.id,
    area,
    p_customer_id,
    'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    p_terminal_id,
    (opened_at at time zone zone)::date,
    coalesce(p_discount_ids, '{}'::uuid[]),
    actor.user_id
  )
  returning id into bill_id;

  for line in select value from jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(actor.restaurant_id, bill_id, line);
  end loop;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill_id,
    actor.user_id,
    'placed',
    null,
    jsonb_build_object(
      'status', 'open',
      'bill_no', bill_no,
      'total_paise', (composed->>'total_paise')::bigint
    )
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', bill_id,
    'bill_no', bill_no,
    'status', 'open',
    'subtotal_paise', (composed->>'subtotal_paise')::bigint,
    'discount_paise', (composed->>'discount_paise')::bigint,
    'tax_breakup', composed->'tax_breakup',
    'round_off_paise', (composed->>'round_off_paise')::bigint,
    'total_paise', (composed->>'total_paise')::bigint
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

CREATE FUNCTION app.place_register(p_table_id uuid, p_order_type order_type, p_lines jsonb, p_customer_id uuid, p_terminal_id uuid, p_discount_ids uuid[], p_notes text[], p_order_note text, p_floor_id uuid DEFAULT NULL::uuid, p_service_area text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  placed jsonb;
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  placed := app.place_order(
    p_table_id,
    p_order_type,
    p_lines,
    p_customer_id,
    p_terminal_id,
    p_discount_ids,
    p_floor_id,
    p_service_area
  );
  perform app.set_line_notes((placed->>'id')::uuid, p_notes, p_order_note);
  update app.discount_approvals
  set used_at = pg_catalog.now()
  where restaurant_id = actor.restaurant_id
    and caller_user_id = actor.user_id
    and used_at is null
    and rule_id = any (coalesce(p_discount_ids, '{}'::uuid[]));
  return placed;
end;
$function$;

revoke all on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid, text) from public, anon;
grant execute on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid, text) to authenticated;
revoke all on function app.place_register(uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text, uuid, text) from public, anon;
grant execute on function app.place_register(uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text, uuid, text) to authenticated;