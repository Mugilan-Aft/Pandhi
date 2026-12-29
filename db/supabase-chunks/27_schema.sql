create or replace function app.bulk_settled_bills(
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'legalName', restaurant.legal_name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'businessDate' desc, page.item->>'billNo' desc)
      from (
        select jsonb_build_object(
          'billId', settled.bill_id,
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'tableName', tbl.name,
          'note', bill.note,
          'subtotalPaise', bill.subtotal_paise,
          'roundOffPaise', bill.round_off_paise,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'kind', line.kind,
              'name', line.item_name,
              'variant', line.variant_name,
              'note', line.note,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb),
          'payments', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', pay.id,
              'method', pay.method,
              'amountPaise', pay.amount_paise,
              'providerPaymentId', pay.provider_payment_id
            ) order by pay.created_at)
            from public.payments as pay
            where pay.bill_id = settled.bill_id
              and pay.status = 'captured'
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bills as bill on bill.id = settled.bill_id
        left join public.dining_tables as tbl on tbl.id = bill.table_id
        order by settled.business_date desc, settled.bill_no desc
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.expire_stale_reservations(uuid) from public;
revoke all on function app.set_reservation_grace_minutes(integer) from public;
revoke all on function app.reserve_table(uuid, text, text, integer, timestamptz) from public;
revoke all on function app.top_pos_discounts(integer) from public;

grant execute on function app.expire_stale_reservations(uuid) to authenticated, service_role;
grant execute on function app.set_reservation_grace_minutes(integer) to authenticated, service_role;
grant execute on function app.reserve_table(uuid, text, text, integer, timestamptz) to authenticated, service_role;
grant execute on function app.top_pos_discounts(integer) to authenticated, service_role;

-- >>> 20261128190000_attendance_kiosk_and_shift_checklists.sql
-- Shared PC attendance kiosk (staff roster, today status, late detection, place check settings),
-- shift opening/closing checklists, denomination cash counts, and conditional handover note.

alter table public.attendance_settings
  add column if not exists shift_start_minute integer not null default 570
  constraint attendance_settings_start_minute_chk
  check (shift_start_minute between 0 and 1439);

create table if not exists public.shift_checklist_templates (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  kind text not null check (kind in ('opening', 'closing')),
  label text not null,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists shift_checklist_templates_restaurant_id_idx
  on public.shift_checklist_templates (restaurant_id);

create index if not exists shift_checklist_templates_active_idx
  on public.shift_checklist_templates (restaurant_id, kind, sort_order)
  where active;

drop trigger if exists shift_checklist_templates_touch on public.shift_checklist_templates;
create trigger shift_checklist_templates_touch
before update on public.shift_checklist_templates
for each row execute function app.touch_updated_at();

alter table public.shift_checklist_templates enable row level security;
alter table public.shift_checklist_templates force row level security;

drop policy if exists shift_checklist_templates_tenant_read on public.shift_checklist_templates;
create policy shift_checklist_templates_tenant_read on public.shift_checklist_templates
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

insert into public.shift_checklist_templates (restaurant_id, kind, label, sort_order, active)
select r.id, seed.kind, seed.label, seed.sort_order, true
from public.restaurants as r
cross join (
  values
    ('opening', 'Count opening cash drawer float', 1),
    ('opening', 'Verify thermal printer paper and UPI terminal', 2),
    ('closing', 'Clear open table bills and pending UPI confirmations', 1),
    ('closing', 'Count cash drawer by denomination', 2),
    ('closing', 'Lock cash box and power down counter station', 3)
) as seed (kind, label, sort_order)
where not exists (
  select 1
  from public.shift_checklist_templates as existing
  where existing.restaurant_id = r.id
);

alter table public.shifts
  add column if not exists opening_checklist jsonb not null default '[]'::jsonb,
  add column if not exists closing_checklist jsonb not null default '[]'::jsonb,
  add column if not exists closing_denominations jsonb;

alter table public.shifts drop constraint if exists shifts_closed_chk;
alter table public.shifts
  add constraint shifts_closed_chk check (
    status = 'open'
    or (
      counted_cash_paise is not null
      and expected_cash_paise is not null
      and variance_paise is not null
      and closed_at is not null
      and closed_by is not null
      and (
        variance_paise = 0
        or nullif(btrim(coalesce(handover_note, '')), '') is not null
      )
    )
  );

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
$$;

drop function if exists app.clock_in(text, text, double precision, double precision);
create or replace function app.clock_in(
  p_pin text,
  p_ip text,
  p_latitude double precision,
  p_longitude double precision,
  p_user_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.staff%rowtype;
  client_ip inet;
  saved uuid;
  chosen_method public.attendance_method;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  client_ip := app.enforce_attendance_place(
    actor.restaurant_id, p_ip, p_latitude, p_longitude
  );

  if p_user_id is not null then
    if nullif(btrim(coalesce(p_pin, '')), '') is null then
      raise exception 'Enter your PIN to clock in' using errcode = '23514';
    end if;
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.user_id = p_user_id
      and staff_row.active
      and staff_row.pin_hash is not null
      and staff_row.pin_hash = extensions.crypt(btrim(p_pin), staff_row.pin_hash);
    if person.id is null then
      raise exception 'PIN was not accepted' using errcode = '42501';
    end if;
    chosen_method := 'pin';
  elsif nullif(btrim(coalesce(p_pin, '')), '') is null then
    person := actor;
    chosen_method := 'tap';
  else
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.active
      and staff_row.pin_hash is not null
      and staff_row.pin_hash = extensions.crypt(btrim(p_pin), staff_row.pin_hash);
    if person.id is null then
      raise exception 'PIN was not accepted' using errcode = '42501';
    end if;
    chosen_method := 'pin';
  end if;

  if exists (
    select 1 from public.attendance_entries
    where user_id = person.user_id and clock_out_at is null
  ) then
    raise exception 'Clock out before clocking in again' using errcode = '23505';
  end if;

  insert into public.attendance_entries (
    restaurant_id, user_id, method, clock_in_ip, business_date
  )
  values (
    actor.restaurant_id,
    person.user_id,
    chosen_method,
    client_ip,
    app.restaurant_today(actor.restaurant_id)
  )
  returning id into saved;
  return jsonb_build_object('entryId', saved, 'method', chosen_method, 'open', true);
end;
$$;

drop function if exists app.clock_out(text, text, double precision, double precision);
create or replace function app.clock_out(
  p_pin text,
  p_ip text,
  p_latitude double precision,
  p_longitude double precision,
  p_user_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.staff%rowtype;
  client_ip inet;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  client_ip := app.enforce_attendance_place(
    actor.restaurant_id, p_ip, p_latitude, p_longitude
  );

  if p_user_id is not null then
    if nullif(btrim(coalesce(p_pin, '')), '') is null then
      raise exception 'Enter your PIN to clock out' using errcode = '23514';
    end if;
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.user_id = p_user_id
      and staff_row.active
      and staff_row.pin_hash is not null
      and staff_row.pin_hash = extensions.crypt(btrim(p_pin), staff_row.pin_hash);
    if person.id is null then
      raise exception 'PIN was not accepted' using errcode = '42501';
    end if;
  elsif nullif(btrim(coalesce(p_pin, '')), '') is null then
    person := actor;
  else
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.active
      and staff_row.pin_hash is not null
      and staff_row.pin_hash = extensions.crypt(btrim(p_pin), staff_row.pin_hash);
    if person.id is null then
      raise exception 'PIN was not accepted' using errcode = '42501';
    end if;
  end if;

  update public.attendance_entries
  set clock_out_at = pg_catalog.now(), clock_out_ip = client_ip
  where user_id = person.user_id
    and restaurant_id = actor.restaurant_id
    and clock_out_at is null
  returning id into saved;
  if saved is null then
    raise exception 'Nobody with that PIN is clocked in' using errcode = 'P0002';
  end if;
  return jsonb_build_object('entryId', saved, 'open', false);
end;
$$;

create or replace function app.shift_report(p_shift_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.shifts%rowtype;
  till public.terminals%rowtype;
  cash_paid bigint;
  dropped bigint;
  spent bigint;
  expected bigint;
  counted bigint;
  variance bigint;
  mix jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into saved
  from public.shifts
  where id = p_shift_id
    and restaurant_id = actor.restaurant_id;
  if saved.id is null then
    raise exception 'Shift was not found' using errcode = 'P0002';
  end if;
  select * into till from public.terminals where id = saved.terminal_id;
  if saved.status = 'closed' then
    expected := saved.expected_cash_paise;
    counted := saved.counted_cash_paise;
    variance := saved.variance_paise;
  else
    expected := app.expected_cash(saved.id);
    counted := null;
    variance := null;
  end if;
  select coalesce(sum(payment.amount_paise), 0)
  into cash_paid
  from public.payments as payment
  join public.bills as bill on bill.id = payment.bill_id
  where bill.shift_id = saved.id
    and bill.status = 'settled'
    and payment.method = 'cash'
    and payment.status = 'captured';
  select coalesce(sum(drop_row.amount_paise), 0)
  into dropped
  from public.cash_drops as drop_row
  where drop_row.shift_id = saved.id;
  select coalesce(sum(expense.amount_paise), 0)
  into spent
  from public.expenses as expense
  where expense.shift_id = saved.id
    and expense.payment_mode = 'cash'
    and expense.status = 'approved'
    and not expense.is_template;
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'method', grouped.method,
        'channelLabel', grouped.channel_label,
        'amountPaise', grouped.amount_paise
      )
      order by grouped.method, grouped.channel_label
    ),
    '[]'::jsonb
  )
  into mix
  from (
    select
      payment.method,
      channel.label as channel_label,
      sum(payment.amount_paise) as amount_paise
    from public.payments as payment
    join public.bills as bill on bill.id = payment.bill_id
    left join public.payment_channels as channel on channel.id = payment.channel_id
    where bill.shift_id = saved.id
      and bill.status = 'settled'
      and payment.status = 'captured'
    group by payment.method, channel.label
  ) as grouped;

  return jsonb_build_object(
    'shiftId', saved.id,
    'terminalId', saved.terminal_id,
    'terminalName', coalesce(till.name, 'Terminal'),
    'status', saved.status,
    'businessDate', saved.business_date,
    'openedAt', saved.opened_at,
    'closedAt', saved.closed_at,
    'openingCashPaise', saved.opening_cash_paise,
    'cashPaymentsPaise', cash_paid,
    'cashDropsPaise', dropped,
    'cashExpensesPaise', spent,
    'expectedCashPaise', expected,
    'countedCashPaise', counted,
    'variancePaise', variance,
    'handoverNote', saved.handover_note,
    'openingChecklist', coalesce(saved.opening_checklist, '[]'::jsonb),
    'closingChecklist', coalesce(saved.closing_checklist, '[]'::jsonb),
    'closingDenominations', saved.closing_denominations,
    'paymentMix', mix
  );
end;
$$;

create or replace function app.shift_desk(p_terminal_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  opened uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select id into opened
  from public.shifts
  where restaurant_id = actor.restaurant_id
    and terminal_id = p_terminal_id
    and status = 'open';
  return jsonb_build_object(
    'openShift', case when opened is null then null else app.shift_report(opened) end,
    'canEditChecklists', actor.role = 'owner',
    'checklists', jsonb_build_object(
      'opening', coalesce((
        select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order, t.created_at)
        from public.shift_checklist_templates as t
        where t.restaurant_id = actor.restaurant_id
          and t.kind = 'opening'
          and t.active
      ), '[]'::jsonb),
      'closing', coalesce((
        select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order, t.created_at)
        from public.shift_checklist_templates as t
        where t.restaurant_id = actor.restaurant_id
          and t.kind = 'closing'
          and t.active
      ), '[]'::jsonb)
    ),
    'recent', coalesce((
      select jsonb_agg(app.shift_report(recent.id) order by recent.opened_at desc)
      from (
        select id, opened_at
        from public.shifts
        where restaurant_id = actor.restaurant_id
          and (p_terminal_id is null or terminal_id = p_terminal_id)
          and status = 'closed'
        order by opened_at desc
        limit 8
      ) as recent
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.save_shift_checklists(
  p_opening text[],
  p_closing text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item_label text;
  idx integer;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  update public.shift_checklist_templates
  set active = false
  where restaurant_id = actor.restaurant_id
    and active;

  idx := 0;
  if p_opening is not null then
    foreach item_label in array p_opening loop
      item_label := left(btrim(coalesce(item_label, '')), 120);
      if item_label <> '' then
        idx := idx + 1;
        insert into public.shift_checklist_templates (
          restaurant_id, kind, label, sort_order, active
        )
        values (actor.restaurant_id, 'opening', item_label, idx, true);
      end if;
    end loop;
  end if;

  idx := 0;
  if p_closing is not null then
    foreach item_label in array p_closing loop
      item_label := left(btrim(coalesce(item_label, '')), 120);
      if item_label <> '' then
        idx := idx + 1;
        insert into public.shift_checklist_templates (
          restaurant_id, kind, label, sort_order, active
        )
        values (actor.restaurant_id, 'closing', item_label, idx, true);
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'opening', coalesce((
      select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order, t.created_at)
      from public.shift_checklist_templates as t
      where t.restaurant_id = actor.restaurant_id
        and t.kind = 'opening'
        and t.active
    ), '[]'::jsonb),
    'closing', coalesce((
      select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order, t.created_at)
      from public.shift_checklist_templates as t
      where t.restaurant_id = actor.restaurant_id
        and t.kind = 'closing'
        and t.active
    ), '[]'::jsonb)
  );
end;
$$;

drop function if exists app.open_shift(uuid, bigint);
create or replace function app.open_shift(
  p_terminal_id uuid,
  p_opening_cash_paise bigint,
  p_checked_ids uuid[] default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  opened uuid;
  missing_count bigint;
  snapshot jsonb := '[]'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_opening_cash_paise is null or p_opening_cash_paise < 0 then
    raise exception 'Enter the opening cash' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.shifts
    where terminal_id = p_terminal_id and status = 'open'
  ) then
    raise exception 'This terminal already has an open shift' using errcode = '23505';
  end if;

  if p_checked_ids is not null then
    select count(*) into missing_count
    from public.shift_checklist_templates as t
    where t.restaurant_id = actor.restaurant_id
      and t.kind = 'opening'
      and t.active
      and not (t.id = any(p_checked_ids));
    if missing_count > 0 then
      raise exception 'Complete every opening checklist task first' using errcode = '23514';
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order), '[]'::jsonb)
    into snapshot
    from public.shift_checklist_templates as t
    where t.restaurant_id = actor.restaurant_id
      and t.kind = 'opening'
      and t.active;
  end if;

  insert into public.shifts (
    restaurant_id, terminal_id, opened_by, opening_cash_paise, business_date, opening_checklist
  )
  values (
    actor.restaurant_id,
    p_terminal_id,
    actor.user_id,
    p_opening_cash_paise,
    app.restaurant_today(actor.restaurant_id),
    snapshot
  )
  returning id into opened;
  return app.shift_report(opened);
end;
$$;

drop function if exists app.close_shift(uuid, bigint, text);
create or replace function app.close_shift(
  p_shift_id uuid,
  p_counted_cash_paise bigint,
  p_handover_note text,
  p_checked_ids uuid[] default null,
  p_denominations jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.shifts%rowtype;
  expected bigint;
  variance bigint;
  clean_note text;
  missing_count bigint;
  snapshot jsonb := '[]'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_counted_cash_paise is null or p_counted_cash_paise < 0 then
    raise exception 'Enter the counted cash' using errcode = '23514';
  end if;
  clean_note := nullif(left(btrim(coalesce(p_handover_note, '')), 500), '');

  select * into saved
  from public.shifts
  where id = p_shift_id
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null then
    raise exception 'Shift was not found' using errcode = 'P0002';
  end if;
  if saved.status <> 'open' then
    raise exception 'This shift is already closed' using errcode = '42501';
  end if;

  if p_checked_ids is not null then
    select count(*) into missing_count
    from public.shift_checklist_templates as t
    where t.restaurant_id = actor.restaurant_id
      and t.kind = 'closing'
      and t.active
      and not (t.id = any(p_checked_ids));
    if missing_count > 0 then
      raise exception 'Complete every closing checklist task first' using errcode = '23514';
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label) order by t.sort_order), '[]'::jsonb)
    into snapshot
    from public.shift_checklist_templates as t
    where t.restaurant_id = actor.restaurant_id
      and t.kind = 'closing'
      and t.active;
  end if;

  perform app.materialise_recurring_expenses();
  expected := app.expected_cash(saved.id);
  variance := p_counted_cash_paise - expected;
  if variance <> 0 and clean_note is null then
    raise exception 'Enter a handover note when cash variance is not zero' using errcode = '23514';
  end if;

  update public.shifts
  set
    status = 'closed',
    counted_cash_paise = p_counted_cash_paise,
    expected_cash_paise = expected,
    variance_paise = variance,
    handover_note = clean_note,
    closing_checklist = snapshot,
    closing_denominations = p_denominations,
    closed_by = actor.user_id,
    closed_at = pg_catalog.now()
  where id = saved.id;
  return app.shift_report(saved.id);
end;
$$;

revoke all on function app.clock_in(text, text, double precision, double precision, uuid) from public, anon;
revoke all on function app.clock_out(text, text, double precision, double precision, uuid) from public, anon;
revoke all on function app.open_shift(uuid, bigint, uuid[]) from public, anon;
revoke all on function app.close_shift(uuid, bigint, text, uuid[], jsonb) from public, anon;
revoke all on function app.save_shift_checklists(text[], text[]) from public, anon;

grant execute on function app.clock_in(text, text, double precision, double precision, uuid) to authenticated, service_role;
grant execute on function app.clock_out(text, text, double precision, double precision, uuid) to authenticated, service_role;
grant execute on function app.open_shift(uuid, bigint, uuid[]) to authenticated, service_role;
grant execute on function app.close_shift(uuid, bigint, text, uuid[], jsonb) to authenticated, service_role;
grant execute on function app.save_shift_checklists(text[], text[]) to authenticated, service_role;