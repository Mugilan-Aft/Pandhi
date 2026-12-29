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

-- >>> 20261128180000_reservations_and_pos_enhancements.sql
-- Reservations with auto-release grace period, top POS discounts helper,
-- enriched settled bills payload for Reports > Bills, and tighter delete/refund role checks.

alter table public.restaurants
  add column if not exists reservation_grace_minutes integer not null default 15
  constraint restaurants_reservation_grace_minutes_chk
  check (reservation_grace_minutes between 1 and 240);

create table if not exists public.reservations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  guest_name text not null,
  phone text not null,
  party_size integer not null check (party_size between 1 and 99),
  reserved_for timestamptz not null,
  grace_minutes integer not null default 15 check (grace_minutes between 1 and 240),
  status text not null default 'active' check (status in ('active', 'seated', 'released', 'cancelled')),
  released_at timestamptz,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists reservations_restaurant_id_idx
  on public.reservations (restaurant_id);

create unique index if not exists reservations_active_table_uidx
  on public.reservations (table_id)
  where status = 'active';

create index if not exists reservations_active_due_idx
  on public.reservations (reserved_for)
  where status = 'active';

drop trigger if exists reservations_touch_updated_at on public.reservations;
create trigger reservations_touch_updated_at
before update on public.reservations
for each row execute function app.touch_updated_at();

alter table public.reservations enable row level security;
alter table public.reservations force row level security;

drop policy if exists reservations_tenant_read on public.reservations;
create policy reservations_tenant_read on public.reservations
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

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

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

create or replace function app.expire_stale_reservations(p_restaurant_id uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_restaurant uuid;
  released_count integer := 0;
  tbl uuid;
  released_tables uuid[] := '{}'::uuid[];
begin
  if auth.uid() is not null then
    target_restaurant := coalesce(p_restaurant_id, (select app.current_restaurant_id()));
    if target_restaurant is distinct from (select app.current_restaurant_id()) then
      raise exception 'Not permitted for another restaurant' using errcode = '42501';
    end if;
  else
    target_restaurant := p_restaurant_id;
  end if;

  with expired as (
    update public.reservations
    set status = 'released',
        released_at = pg_catalog.now()
    where status = 'active'
      and (target_restaurant is null or restaurant_id = target_restaurant)
      and reserved_for + pg_catalog.make_interval(mins => grace_minutes) <= pg_catalog.now()
    returning table_id
  )
  select count(*)::integer, coalesce(array_agg(distinct table_id), '{}'::uuid[])
  into released_count, released_tables
  from expired;

  if array_length(released_tables, 1) is not null then
    update app.table_reservations
    set active = false
    where table_id = any(released_tables)
      and active;

    foreach tbl in array released_tables loop
      perform app.refresh_table_status(tbl);
    end loop;
  end if;

  return released_count;
end;
$$;

do $cron$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid)
    from cron.job
    where jobname = 'expire-stale-reservations';

    perform cron.schedule(
      'expire-stale-reservations',
      '* * * * *',
      $$select app.expire_stale_reservations();$$
    );
  end if;
exception
  when others then
    null;
end;
$cron$;

create or replace function app.touch_table_from_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    perform app.refresh_table_status(old.table_id);
    return old;
  end if;
  if new.table_id is not null and new.status = 'open' then
    update public.reservations
    set status = 'seated',
        released_at = pg_catalog.now()
    where table_id = new.table_id
      and status = 'active';
  end if;
  if tg_op = 'UPDATE' then
    perform app.refresh_table_status(old.table_id);
  end if;
  perform app.refresh_table_status(new.table_id);
  return new;
end;
$$;

create or replace function app.set_reservation_grace_minutes(p_minutes integer)
returns integer
language plpgsql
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
  if p_minutes is null or p_minutes < 1 or p_minutes > 240 then
    raise exception 'Grace period must be between 1 and 240 minutes' using errcode = '22023';
  end if;
  update public.restaurants
  set reservation_grace_minutes = p_minutes
  where id = actor.restaurant_id;
  return p_minutes;
end;
$$;

drop function if exists app.reserve_table(uuid, text);

create or replace function app.reserve_table(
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
  seated public.dining_tables%rowtype;
  grace integer;
  cleaned_name text := left(btrim(coalesce(p_guest_name, '')), 80);
  digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  created public.reservations%rowtype;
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

  select * into seated
  from public.dining_tables
  where id = p_table_id and restaurant_id = actor.restaurant_id;
  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.bills
    where table_id = seated.id and status = 'open'
  ) then
    raise exception 'An open bill cannot be reserved' using errcode = '23514';
  end if;

  select coalesce(reservation_grace_minutes, 15) into grace
  from public.restaurants
  where id = actor.restaurant_id;

  update public.reservations
  set status = 'cancelled',
      released_at = pg_catalog.now()
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and status = 'active';

  update app.table_reservations
  set active = false
  where table_id = seated.id and active;

  insert into public.reservations (
    restaurant_id,
    table_id,
    guest_name,
    phone,
    party_size,
    reserved_for,
    grace_minutes,
    status,
    created_by
  )
  values (
    actor.restaurant_id,
    seated.id,
    cleaned_name,
    digits,
    p_party_size,
    p_reserved_for,
    grace,
    'active',
    actor.user_id
  )
  returning * into created;

  perform app.refresh_table_status(seated.id);

  return jsonb_build_object(
    'id', created.id,
    'table_id', created.table_id,
    'guest_name', created.guest_name,
    'phone', created.phone,
    'party_size', created.party_size,
    'reserved_for', created.reserved_for,
    'grace_minutes', created.grace_minutes,
    'status', created.status
  );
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
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  update public.reservations
  set status = 'cancelled',
      released_at = pg_catalog.now()
  where table_id = p_table_id
    and restaurant_id = actor.restaurant_id
    and status = 'active';

  update app.table_reservations
  set active = false
  where table_id = p_table_id and restaurant_id = actor.restaurant_id and active;

  perform app.refresh_table_status(p_table_id);
  return jsonb_build_object('table_id', p_table_id, 'status', 'free');
end;
$$;

create or replace function app.top_pos_discounts(p_limit integer default 3)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  lim integer := greatest(1, least(coalesce(p_limit, 3), 10));
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  return coalesce((
    select jsonb_agg(jsonb_build_object('id', ranked.id, 'uses', ranked.uses) order by ranked.uses desc, ranked.name asc)
    from (
      select
        rule.id,
        rule.name,
        count(used.rule_id)::bigint as uses
      from public.discount_rules as rule
      left join (
        select unnest(bill.discount_rule_ids) as rule_id
        from public.bills as bill
        where bill.restaurant_id = actor.restaurant_id
          and bill.status <> 'void'
      ) as used on used.rule_id = rule.id
      where rule.restaurant_id = actor.restaurant_id
        and rule.active
      group by rule.id, rule.name
      order by count(used.rule_id) desc, rule.name asc
      limit lim
    ) as ranked
  ), '[]'::jsonb);
end;
$$;

-- Tighten cashier permissions: cashier cannot delete (void) bills or record refunds.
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

create or replace function app.request_bill_action(
  p_bill_id uuid,
  p_action text,
  p_reason_code text,
  p_reason text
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
  request_id uuid;
  previous text;
  notices jsonb;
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
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_action_requests (
    restaurant_id, bill_id, action, reason_code, reason, requested_by
  )
  values (actor.restaurant_id, bill.id, p_action, code, reason, actor.user_id)
  returning id into request_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    p_action || '_requested',
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', bill.status,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'request_id', request_id
    ),
    reason
  );
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    p_action || '_requested',
    'Bill action requested',
    bill.bill_no || ' ' || p_action || '. ' || reason,
    bill.total_paise
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', request_id,
    'status', 'pending',
    'notifications', notices
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.record_refund(
  p_payment_id uuid,
  p_amount_paise bigint,
  p_reason text,
  p_reference text,
  p_manager_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  payment public.payments%rowtype;
  channel public.payment_channels%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  approver uuid;
  already bigint;
  previous text;
  refund_id uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'Refund amount must be a positive number of paise' using errcode = '23514';
  end if;
  select * into payment
  from public.payments
  where id = p_payment_id
    and restaurant_id = actor.restaurant_id
  for update;
  if payment.id is null or payment.status <> 'captured' then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  if payment.channel_id is not null then
    select * into channel from public.payment_channels where id = payment.channel_id;
    if channel.type = 'razorpay' then
      raise exception 'Refund a Razorpay payment through Razorpay' using errcode = '42501';
    end if;
  end if;
  if payment.method in ('cash', 'upi') then
    approver := app.manager_approver(p_manager_pin);
    if approver is null then
      raise exception 'A manager PIN is required' using errcode = '42501';
    end if;
  else
    approver := actor.user_id;
  end if;
  select coalesce(sum(amount_paise), 0) into already
  from public.payment_refunds
  where payment_id = payment.id;
  if already + p_amount_paise > payment.amount_paise then
    raise exception 'The refund is larger than the payment' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.payment_refunds (
    restaurant_id, payment_id, amount_paise, reason, reference, approved_by, created_by
  )
  values (
    actor.restaurant_id,
    payment.id,
    p_amount_paise,
    reason,
    nullif(btrim(coalesce(p_reference, '')), ''),
    approver,
    actor.user_id
  )
  returning id into refund_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, reason, after
  )
  values (
    actor.restaurant_id,
    payment.bill_id,
    actor.user_id,
    'refund_recorded',
    reason,
    jsonb_build_object(
      'payment_id', payment.id,
      'amount_paise', p_amount_paise,
      'reference', nullif(btrim(coalesce(p_reference, '')), '')
    )
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', refund_id, 'amount_paise', p_amount_paise);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;