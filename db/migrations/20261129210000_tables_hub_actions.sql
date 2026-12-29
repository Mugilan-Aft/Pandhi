-- Reservation edit/no-show transitions and QR request acknowledgement for /tables.
-- Reuses existing reservations, service_requests, and refresh_table_status flows.

alter table public.reservations
  drop constraint if exists reservations_status_check,
  drop constraint if exists reservations_status_chk;

alter table public.reservations
  add constraint reservations_status_check
  check (status in ('active', 'seated', 'released', 'cancelled', 'no_show'));

alter table public.service_requests
  add column if not exists acknowledged_at timestamptz,
  add column if not exists acknowledged_by uuid references auth.users (id);

create or replace function app.update_reservation(
  p_reservation_id uuid,
  p_table_id uuid,
  p_guest_name text,
  p_phone text,
  p_party_size integer,
  p_reserved_for timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  existing public.reservations%rowtype;
  target public.dining_tables%rowtype;
  cleaned_name text := left(btrim(coalesce(p_guest_name, '')), 80);
  digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  updated public.reservations%rowtype;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  if cleaned_name = '' then
    raise exception 'Guest name is required' using errcode = '23514';
  end if;
  if digits !~ '^[0-9]{8,15}$' then
    raise exception 'Enter a valid phone number' using errcode = '22023';
  end if;
  if p_party_size is null or p_party_size < 1 or p_party_size > 99 then
    raise exception 'Party size must be between 1 and 99' using errcode = '22023';
  end if;
  if p_reserved_for is null then
    raise exception 'Reservation time is required' using errcode = '23514';
  end if;

  perform app.expire_stale_reservations(actor.restaurant_id);

  select * into existing
  from public.reservations
  where id = p_reservation_id
    and restaurant_id = actor.restaurant_id
  for update;

  if existing.id is null or existing.status <> 'active' then
    raise exception 'Active reservation was not found' using errcode = 'P0002';
  end if;

  select * into target
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
    and active;

  if target.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.bills
    where table_id = target.id
      and status = 'open'
  ) then
    raise exception 'An open bill cannot be reserved' using errcode = '23514';
  end if;

  if target.id <> existing.table_id and exists (
    select 1
    from public.reservations
    where table_id = target.id
      and restaurant_id = actor.restaurant_id
      and status = 'active'
  ) then
    raise exception 'That table already has an active reservation' using errcode = '23505';
  end if;

  update public.reservations
  set table_id = target.id,
      guest_name = cleaned_name,
      phone = digits,
      party_size = p_party_size,
      reserved_for = p_reserved_for
  where id = existing.id
  returning * into updated;

  if target.id <> existing.table_id then
    perform app.refresh_table_status(existing.table_id);
  end if;
  perform app.refresh_table_status(target.id);

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    null,
    updated.table_id,
    actor.user_id,
    'reservation_updated',
    jsonb_build_object(
      'reservation_id', existing.id,
      'table_id', existing.table_id,
      'guest_name', existing.guest_name,
      'party_size', existing.party_size,
      'reserved_for', existing.reserved_for
    ),
    jsonb_build_object(
      'reservation_id', updated.id,
      'table_id', updated.table_id,
      'guest_name', updated.guest_name,
      'party_size', updated.party_size,
      'reserved_for', updated.reserved_for
    ),
    'Reservation updated'
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', updated.id,
    'table_id', updated.table_id,
    'guest_name', updated.guest_name,
    'phone', updated.phone,
    'party_size', updated.party_size,
    'reserved_for', updated.reserved_for,
    'grace_minutes', updated.grace_minutes,
    'status', updated.status
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.mark_reservation_no_show(p_reservation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  existing public.reservations%rowtype;
  next_status public.table_status;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into existing
  from public.reservations
  where id = p_reservation_id
    and restaurant_id = actor.restaurant_id
  for update;

  if existing.id is null or existing.status <> 'active' then
    raise exception 'Active reservation was not found' using errcode = 'P0002';
  end if;

  update public.reservations
  set status = 'no_show',
      released_at = pg_catalog.now()
  where id = existing.id;

  update app.table_reservations
  set active = false
  where table_id = existing.table_id
    and restaurant_id = actor.restaurant_id
    and active;

  perform app.refresh_table_status(existing.table_id);
  select status into next_status
  from public.dining_tables
  where id = existing.table_id;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    null,
    existing.table_id,
    actor.user_id,
    'reservation_no_show',
    jsonb_build_object(
      'reservation_id', existing.id,
      'status', existing.status,
      'table_id', existing.table_id
    ),
    jsonb_build_object(
      'reservation_id', existing.id,
      'status', 'no_show',
      'table_status', next_status::text,
      'table_id', existing.table_id
    ),
    'Marked reservation no-show'
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', existing.id,
    'status', 'no_show',
    'table_id', existing.table_id,
    'table_status', next_status::text
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.acknowledge_service_request(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  row_data public.service_requests%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  update public.service_requests
  set acknowledged_at = coalesce(acknowledged_at, pg_catalog.now()),
      acknowledged_by = coalesce(acknowledged_by, actor.user_id)
  where id = p_id
    and restaurant_id = actor.restaurant_id
    and status = 'open'
  returning * into row_data;

  if row_data.id is null then
    raise exception 'That request is not open' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'id', row_data.id,
    'status', row_data.status,
    'acknowledged_at', row_data.acknowledged_at
  );
end;
$$;

revoke all on function app.update_reservation(uuid, uuid, text, text, integer, timestamptz) from public, anon;
grant execute on function app.update_reservation(uuid, uuid, text, text, integer, timestamptz) to authenticated, service_role;
revoke all on function app.mark_reservation_no_show(uuid) from public, anon;
grant execute on function app.mark_reservation_no_show(uuid) to authenticated, service_role;
revoke all on function app.acknowledge_service_request(uuid) from public, anon;
grant execute on function app.acknowledge_service_request(uuid) to authenticated, service_role;
