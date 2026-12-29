create or replace function app.perform_bill_action(
  p_bill_id uuid,
  p_action text,
  p_reason_code text,
  p_reason text,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  previous text;
  fresh_no text;
  fresh_id uuid;
  notices jsonb := '[]'::jsonb;
  event_action text;
begin
  if p_action not in ('void', 'return', 'edit') then
    raise exception 'That bill action is not recognised' using errcode = '22023';
  end if;
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.require_bill_authority(p_pin);
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if p_action = 'return' and bill.status <> 'settled' then
    raise exception 'Only a settled bill can be returned' using errcode = '42501';
  end if;
  if p_action in ('void', 'edit') and bill.status not in ('open', 'settled') then
    raise exception 'This bill cannot be voided' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if p_action = 'return' then
    fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
      subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
      business_date, created_by, credits_bill_id
    )
    values (
      bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
      'returned', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
      bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id, bill.id
    )
    returning id into fresh_id;
    event_action := 'returned';
  else
    update public.bills
    set status = 'void'
    where id = bill.id;
    event_action := 'voided';
    if p_action = 'edit' then
      fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
      insert into public.bills (
        restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
        subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
        business_date, created_by, replaces_bill_id, discount_rule_ids, note
      )
      values (
        bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
        'open', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
        bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id,
        bill.id, bill.discount_rule_ids, bill.note
      )
      returning id into fresh_id;
      insert into public.bill_lines (
        restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
        item_name, variant_name, addon_snapshot, qty, unit_price_paise, tax_rate_bp,
        tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order, note
      )
      select
        line.restaurant_id, fresh_id, line.kind, line.menu_item_id, line.variant_id,
        line.category_id, line.item_name, line.variant_name, line.addon_snapshot, line.qty,
        line.unit_price_paise, line.tax_rate_bp, line.tax_inclusive, line.line_discount_paise,
        line.tax_paise, line.line_total_paise, line.sort_order, line.note
      from public.bill_lines as line
      where line.bill_id = bill.id;
      event_action := 'reissued';
    end if;
  end if;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', case when p_action = 'return' then bill.status else 'void' end,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'linked_bill_id', fresh_id,
      'linked_bill_no', fresh_no
    ),
    reason
  );
  if p_action = 'edit' then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id,
      bill.id,
      actor.user_id,
      'reissued',
      jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
      jsonb_build_object(
        'status', 'open',
        'total_paise', bill.total_paise,
        'reason_code', code,
        'linked_bill_id', fresh_id,
        'linked_bill_no', fresh_no
      ),
      reason
    );
  end if;
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    case p_action
      when 'return' then 'Bill returned'
      when 'edit' then 'Bill voided and reissued'
      else 'Bill voided'
    end,
    bill.bill_no || ' ' || code::text || '. ' || reason,
    bill.total_paise
  );
  perform app.reverse_bill_stock(
    bill.id,
    case when p_action = 'return' then 'return' else 'void' end
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', case when p_action = 'return' then bill.status else 'void' end,
    'total_paise', bill.total_paise,
    'linked_bill_id', fresh_id,
    'linked_bill_no', fresh_no,
    'notifications', notices
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

-- >>> 20261129200000_free_table_actions.sql
-- Table-freeing actions: cancel empty bills, clear bill requests without deleting
-- history, record table audit events on reservations/bill actions, and derive
-- dining_tables.status solely inside app.refresh_table_status.

alter table public.bill_events
  alter column bill_id drop not null,
  add column if not exists table_id uuid references public.dining_tables (id),
  add column if not exists handled_at timestamptz,
  add column if not exists handled_by uuid references auth.users (id);

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'bill_events_target_check'
      and conrelid = 'public.bill_events'::regclass
  ) then
    alter table public.bill_events
      add constraint bill_events_target_check
      check (bill_id is not null or table_id is not null);
  end if;
end $$;

create index if not exists bill_events_table_id_idx
  on public.bill_events (table_id)
  where table_id is not null;

create or replace function app.refresh_table_status(p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  next_status public.table_status;
begin
  if p_table_id is null then
    return;
  end if;

  if exists (
    select 1
    from public.bills as bill
    join public.bill_events as event on event.bill_id = bill.id
    where bill.table_id = p_table_id
      and bill.status = 'open'
      and event.action = 'bill_requested'
      and event.handled_at is null
  ) then
    next_status := 'bill_requested';
  elsif exists (
    select 1
    from public.bills as bill
    where bill.table_id = p_table_id
      and bill.status = 'open'
  ) then
    next_status := 'occupied';
  elsif exists (
    select 1
    from public.reservations as reservation
    where reservation.table_id = p_table_id
      and reservation.status = 'active'
  ) or exists (
    select 1
    from app.table_reservations as legacy
    where legacy.table_id = p_table_id
      and legacy.active
  ) then
    next_status := 'reserved';
  else
    next_status := 'free';
  end if;

  update public.dining_tables
  set status = next_status
  where id = p_table_id
    and status is distinct from next_status;
end;
$$;

create or replace function app.touch_table_from_bill_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated uuid;
begin
  if new.bill_id is not null then
    select table_id into seated
    from public.bills
    where id = new.bill_id;
  end if;
  perform app.refresh_table_status(coalesce(seated, new.table_id));
  return new;
end;
$$;

create or replace function app.cancel_empty_bill(p_bill_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
  next_table_status public.table_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;

  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be cancelled' using errcode = '42501';
  end if;
  if exists (
    select 1
    from public.bill_lines as line
    where line.bill_id = bill.id
  ) or bill.total_paise <> 0 or exists (
    select 1
    from public.payments as payment
    where payment.bill_id = bill.id
  ) then
    raise exception 'Bills with items cannot be cancelled without settling or manager void'
      using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  update public.bills
  set status = 'void'
  where id = bill.id;

  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    bill.table_id,
    actor.user_id,
    'empty_bill_cancelled',
    jsonb_build_object(
      'status', bill.status,
      'total_paise', bill.total_paise,
      'table_id', bill.table_id
    ),
    jsonb_build_object(
      'status', 'void',
      'total_paise', bill.total_paise,
      'table_id', bill.table_id
    ),
    'Empty bill cancelled'
  );

  if bill.table_id is not null then
    perform app.refresh_table_status(bill.table_id);
    select status into next_table_status
    from public.dining_tables
    where id = bill.table_id;
  end if;

  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', 'void',
    'table_id', bill.table_id,
    'table_status', next_table_status::text
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.clear_bill_request(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  open_bill public.bills%rowtype;
  cleared_count integer := 0;
  bill_cleared integer := 0;
  handled_ts timestamptz := pg_catalog.now();
  previous text;
  next_table_status public.table_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
  for update;

  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  for open_bill in
    select *
    from public.bills as bill
    where bill.table_id = seated.id
      and bill.restaurant_id = actor.restaurant_id
      and bill.status = 'open'
    for update
  loop
    update public.bill_events as event
    set handled_at = handled_ts,
        handled_by = actor.user_id
    where event.bill_id = open_bill.id
      and event.action = 'bill_requested'
      and event.handled_at is null;

    get diagnostics bill_cleared = row_count;
    if bill_cleared > 0 then
      cleared_count := cleared_count + bill_cleared;
      insert into public.bill_events (
        restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
      )
      values (
        actor.restaurant_id,
        open_bill.id,
        seated.id,
        actor.user_id,
        'bill_request_cleared',
        jsonb_build_object(
          'status', seated.status,
          'total_paise', open_bill.total_paise,
          'table_id', seated.id
        ),
        jsonb_build_object(
          'status', 'occupied',
          'total_paise', open_bill.total_paise,
          'table_id', seated.id,
          'cleared', bill_cleared
        ),
        'Bill request cleared'
      );
    end if;
  end loop;

  if cleared_count = 0 then
    perform app.restore_bill_write(previous);
    raise exception 'No active bill request on this table' using errcode = 'P0002';
  end if;

  perform app.refresh_table_status(seated.id);
  select status into next_table_status
  from public.dining_tables
  where id = seated.id;

  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'table_id', seated.id,
    'status', next_table_status::text,
    'cleared', cleared_count
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.release_table(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  next_table_status public.table_status;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
  for update;

  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  update public.reservations
  set status = 'cancelled',
      released_at = pg_catalog.now()
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and status = 'active';

  update app.table_reservations
  set active = false
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and active;

  perform app.refresh_table_status(seated.id);
  select status into next_table_status
  from public.dining_tables
  where id = seated.id;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    null,
    seated.id,
    actor.user_id,
    'reservation_cleared',
    jsonb_build_object('status', seated.status, 'table_id', seated.id),
    jsonb_build_object('status', next_table_status::text, 'table_id', seated.id),
    'Reservation cleared'
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'table_id', seated.id,
    'status', next_table_status::text
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.refresh_table_status(uuid) from public, anon, authenticated;
revoke all on function app.touch_table_from_bill_event() from public, anon, authenticated;
revoke all on function app.cancel_empty_bill(uuid) from public, anon;
grant execute on function app.cancel_empty_bill(uuid) to authenticated, service_role;
revoke all on function app.clear_bill_request(uuid) from public, anon;
grant execute on function app.clear_bill_request(uuid) to authenticated, service_role;
revoke all on function app.release_table(uuid) from public, anon;
grant execute on function app.release_table(uuid) to authenticated, service_role;

-- >>> 20261129210000_tables_hub_actions.sql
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

-- >>> 20261129224500_customer_search_merge_delete.sql
-- Customer search (read-only), merge, and mistaken-customer deletion.

create or replace function app.search_customers(p_query text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_query text;
  digits text;
  cards jsonb := '[]'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  clean_query := left(btrim(coalesce(p_query, '')), 80);
  digits := regexp_replace(clean_query, '\D', '', 'g');
  if clean_query = '' and digits = '' then
    return '[]'::jsonb;
  end if;

  select coalesce(jsonb_agg(card_row), '[]'::jsonb)
  into cards
  from (
    select app.customer_card(c.id) as card_row
    from public.customers as c
    where c.restaurant_id = actor.restaurant_id
      and c.deleted_at is null
      and (
        (
          length(digits) > 0
          and position(digits in coalesce(c.phone, '')) > 0
        )
        or (
          length(clean_query) > 0
          and position(lower(clean_query) in lower(c.name)) > 0
        )
      )
    order by
      case when length(digits) > 0 and c.phone = digits then 0 else 1 end,
      case
        when length(clean_query) > 0
          and position(lower(clean_query) in lower(c.name)) = 1
        then 0
        else 1
      end,
      c.visit_count desc,
      c.name asc,
      c.created_at desc
    limit 12
  ) as matches;

  return cards;
end;
$$;