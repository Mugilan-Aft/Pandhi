create or replace function app.save_expense(
  p_category_id uuid,
  p_amount_paise bigint,
  p_payment_mode text,
  p_vendor_id uuid,
  p_shift_id uuid,
  p_note text,
  p_recurrence text,
  p_next_due_on date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  mode public.payment_method;
  repeat public.expense_recurrence;
  saved public.shifts%rowtype;
  clean_note text;
  next_status public.expense_status;
  saved_expense uuid;
  today date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'Enter the expense amount' using errcode = '23514';
  end if;
  if p_payment_mode not in ('cash', 'card', 'upi', 'other') then
    raise exception 'Payment mode is not recognised' using errcode = '22023';
  end if;
  mode := p_payment_mode::public.payment_method;
  if coalesce(p_recurrence, 'none') not in ('none', 'daily', 'weekly', 'monthly') then
    raise exception 'Recurrence is not recognised' using errcode = '22023';
  end if;
  repeat := coalesce(p_recurrence, 'none')::public.expense_recurrence;
  if repeat <> 'none' and p_next_due_on is null then
    raise exception 'Enter the next due date' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.expense_categories
    where id = p_category_id
      and restaurant_id = actor.restaurant_id
      and active
  ) then
    raise exception 'Category was not found' using errcode = 'P0002';
  end if;
  if p_vendor_id is not null and not exists (
    select 1 from public.vendors
    where id = p_vendor_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Vendor was not found' using errcode = 'P0002';
  end if;
  if p_shift_id is not null then
    select * into saved
    from public.shifts
    where id = p_shift_id
      and restaurant_id = actor.restaurant_id
    for update;
    if saved.id is null or saved.status <> 'open' then
      raise exception 'Choose an open shift' using errcode = '42501';
    end if;
    if mode <> 'cash' then
      raise exception 'Only cash expenses come out of the drawer' using errcode = '23514';
    end if;
    if repeat <> 'none' then
      raise exception 'A repeating expense is not taken from one shift' using errcode = '23514';
    end if;
  end if;
  clean_note := nullif(left(btrim(coalesce(p_note, '')), 300), '');
  next_status := app.expense_status_for(actor.restaurant_id, p_amount_paise);
  today := app.restaurant_today(actor.restaurant_id);
  insert into public.expenses (
    restaurant_id, shift_id, category_id, vendor_id, amount_paise, payment_mode,
    status, note, recurrence, next_due_on, is_template, business_date, created_by,
    approved_by, approved_at
  )
  values (
    actor.restaurant_id,
    case when repeat = 'none' then p_shift_id else null end,
    p_category_id,
    p_vendor_id,
    p_amount_paise,
    mode,
    next_status,
    clean_note,
    repeat,
    case when repeat = 'none' then null else p_next_due_on end,
    repeat <> 'none',
    coalesce(saved.business_date, today),
    actor.user_id,
    case when next_status = 'approved' then actor.user_id else null end,
    case when next_status = 'approved' then pg_catalog.now() else null end
  )
  returning id into saved_expense;
  return jsonb_build_object(
    'expenseId', saved_expense,
    'status', next_status
  );
end;
$$;

create or replace function app.decide_expense(p_expense_id uuid, p_approve boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved uuid;
  next_status public.expense_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  next_status := case when p_approve then 'approved' else 'rejected' end;
  update public.expenses
  set
    status = next_status,
    approved_by = actor.user_id,
    approved_at = pg_catalog.now()
  where id = p_expense_id
    and restaurant_id = actor.restaurant_id
    and status = 'pending'
  returning id into saved;
  if saved is null then
    raise exception 'That expense is not waiting for approval' using errcode = '42501';
  end if;
  return jsonb_build_object('expenseId', saved, 'status', next_status);
end;
$$;

create or replace function app.attach_expense(p_expense_id uuid, p_path text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_path text;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  clean_path := nullif(left(btrim(coalesce(p_path, '')), 300), '');
  if clean_path is null
    or clean_path not like (actor.restaurant_id::text || '/%')
    or clean_path like '%..%'
  then
    raise exception 'The attachment path is not valid' using errcode = '23514';
  end if;
  update public.expenses
  set attachment_path = clean_path
  where id = p_expense_id
    and restaurant_id = actor.restaurant_id
  returning id into saved;
  if saved is null then
    raise exception 'Expense was not found' using errcode = 'P0002';
  end if;
  return jsonb_build_object('expenseId', saved, 'attachmentPath', clean_path);
end;
$$;

create or replace function app.expense_directory()
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  limit_paise bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  perform app.materialise_recurring_expenses();
  select policy.approval_limit_paise into limit_paise
  from public.expense_policies as policy
  where policy.restaurant_id = actor.restaurant_id;
  return jsonb_build_object(
    'approvalLimitPaise', coalesce(limit_paise, 0),
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', category.id,
        'name', category.name,
        'active', category.active
      ) order by category.name)
      from public.expense_categories as category
      where category.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'vendors', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', vendor.id,
        'name', vendor.name
      ) order by vendor.name)
      from public.vendors as vendor
      where vendor.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'expenses', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', expense.id,
        'categoryName', category.name,
        'vendorName', vendor.name,
        'amountPaise', expense.amount_paise,
        'paymentMode', expense.payment_mode,
        'status', expense.status,
        'note', expense.note,
        'attachmentPath', expense.attachment_path,
        'recurrence', expense.recurrence,
        'nextDueOn', expense.next_due_on,
        'isTemplate', expense.is_template,
        'businessDate', expense.business_date,
        'shiftId', expense.shift_id
      ) order by expense.created_at desc)
      from public.expenses as expense
      join public.expense_categories as category on category.id = expense.category_id
      left join public.vendors as vendor on vendor.id = expense.vendor_id
      where expense.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.client_inet(p_ip text)
returns inet
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_ip is null or btrim(p_ip) = '' then
    return null;
  end if;
  return btrim(p_ip)::inet;
exception
  when others then
    return null;
end;
$$;

create or replace function app.enforce_attendance_place(
  p_restaurant_id uuid,
  p_ip text,
  p_latitude double precision,
  p_longitude double precision
)
returns inet
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  settings public.attendance_settings%rowtype;
  client_ip inet;
  distance_m double precision;
begin
  select * into settings
  from public.attendance_settings
  where restaurant_id = p_restaurant_id;
  client_ip := app.client_inet(p_ip);
  if settings.restaurant_id is not null and cardinality(settings.allowed_cidrs) > 0 then
    if client_ip is null or not exists (
      select 1
      from unnest(settings.allowed_cidrs) as allowed (network)
      where client_ip <<= allowed.network
    ) then
      raise exception 'This network cannot clock in' using errcode = '42501';
    end if;
  end if;
  if settings.radius_metres is not null then
    if p_latitude is null or p_longitude is null then
      raise exception 'Location is required to clock in' using errcode = '42501';
    end if;
    distance_m := 2 * 6371000 * asin(sqrt(
      power(sin(radians(p_latitude - settings.latitude) / 2), 2)
      + cos(radians(settings.latitude)) * cos(radians(p_latitude))
        * power(sin(radians(p_longitude - settings.longitude) / 2), 2)
    ));
    if distance_m > settings.radius_metres then
      raise exception 'Clock in from the restaurant' using errcode = '42501';
    end if;
  end if;
  return client_ip;
end;
$$;

create or replace function app.clock_in(
  p_pin text,
  p_ip text,
  p_latitude double precision,
  p_longitude double precision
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
  if nullif(btrim(coalesce(p_pin, '')), '') is null then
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

create or replace function app.clock_out(
  p_pin text,
  p_ip text,
  p_latitude double precision,
  p_longitude double precision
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
  if nullif(btrim(coalesce(p_pin, '')), '') is null then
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

create or replace function app.correct_attendance(
  p_entry_id uuid,
  p_clock_in timestamptz,
  p_clock_out timestamptz,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.attendance_entries%rowtype;
  clean_reason text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  clean_reason := nullif(left(btrim(coalesce(p_reason, '')), 300), '');
  if clean_reason is null then
    raise exception 'Enter the reason for the correction' using errcode = '23514';
  end if;
  if p_clock_in is null then
    raise exception 'Enter the clock-in time' using errcode = '23514';
  end if;
  if p_clock_out is not null and p_clock_out < p_clock_in then
    raise exception 'Clock-out is before clock-in' using errcode = '23514';
  end if;
  select * into saved
  from public.attendance_entries
  where id = p_entry_id
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null then
    raise exception 'Attendance entry was not found' using errcode = 'P0002';
  end if;
  insert into public.attendance_corrections (
    restaurant_id, entry_id, before, after, reason, actor_id
  )
  values (
    actor.restaurant_id,
    saved.id,
    jsonb_build_object('clockInAt', saved.clock_in_at, 'clockOutAt', saved.clock_out_at),
    jsonb_build_object('clockInAt', p_clock_in, 'clockOutAt', p_clock_out),
    clean_reason,
    actor.user_id
  );
  update public.attendance_entries
  set clock_in_at = p_clock_in, clock_out_at = p_clock_out
  where id = saved.id;
  return jsonb_build_object('entryId', saved.id);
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
        'role', summary.role,
        'punches', summary.punches,
        'minutes', summary.minutes
      ) order by summary.role)
      from (
        select
          entry.user_id,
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
        group by entry.user_id, staff_row.role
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

create or replace function app.save_attendance_settings(
  p_allowed_cidrs text,
  p_latitude double precision,
  p_longitude double precision,
  p_radius_metres integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  networks cidr[] := '{}';
  raw_line text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_radius_metres is not null and p_radius_metres <= 0 then
    raise exception 'Enter a fence radius in metres' using errcode = '23514';
  end if;
  if (p_latitude is null) <> (p_longitude is null)
    or (p_radius_metres is null) <> (p_latitude is null)
  then
    raise exception 'Enter latitude, longitude, and a radius together' using errcode = '23514';
  end if;
  if p_allowed_cidrs is not null then
    foreach raw_line in array regexp_split_to_array(p_allowed_cidrs, '\s*,\s*') loop
      if btrim(raw_line) = '' then
        continue;
      end if;
      begin
        networks := networks || btrim(raw_line)::cidr;
      exception
        when others then
          raise exception 'A network address is not valid' using errcode = '22P02';
      end;
    end loop;
  end if;
  insert into public.attendance_settings (
    restaurant_id, allowed_cidrs, latitude, longitude, radius_metres
  )
  values (actor.restaurant_id, networks, p_latitude, p_longitude, p_radius_metres)
  on conflict (restaurant_id) do update
  set
    allowed_cidrs = excluded.allowed_cidrs,
    latitude = excluded.latitude,
    longitude = excluded.longitude,
    radius_metres = excluded.radius_metres;
  return jsonb_build_object(
    'ipRequired', cardinality(networks) > 0,
    'locationRequired', p_radius_metres is not null
  );
end;
$$;

revoke all on function app.expected_cash(uuid) from public, anon, authenticated, service_role;
revoke all on function app.open_shift_id(uuid) from public, anon, authenticated, service_role;
revoke all on function app.expense_status_for(uuid, bigint) from public, anon, authenticated, service_role;
revoke all on function app.materialise_recurring_expenses() from public, anon, authenticated, service_role;
revoke all on function app.client_inet(text) from public, anon, authenticated, service_role;
revoke all on function app.enforce_attendance_place(uuid, text, double precision, double precision)
  from public, anon, authenticated, service_role;

revoke all on function app.shift_report(uuid) from public, anon;
revoke all on function app.open_shift(uuid, bigint) from public, anon;
revoke all on function app.record_cash_drop(uuid, bigint, text) from public, anon;
revoke all on function app.close_shift(uuid, bigint, text) from public, anon;
revoke all on function app.shift_desk(uuid) from public, anon;
revoke all on function app.save_expense_category(uuid, text, boolean) from public, anon;
revoke all on function app.save_expense_policy(bigint) from public, anon;
revoke all on function app.save_expense(uuid, bigint, text, uuid, uuid, text, text, date) from public, anon;
revoke all on function app.decide_expense(uuid, boolean) from public, anon;
revoke all on function app.attach_expense(uuid, text) from public, anon;
revoke all on function app.expense_directory() from public, anon;
revoke all on function app.clock_in(text, text, double precision, double precision) from public, anon;
revoke all on function app.clock_out(text, text, double precision, double precision) from public, anon;
revoke all on function app.correct_attendance(uuid, timestamptz, timestamptz, text) from public, anon;
revoke all on function app.attendance_month(integer, integer) from public, anon;
revoke all on function app.attendance_desk() from public, anon;
revoke all on function app.save_attendance_settings(text, double precision, double precision, integer) from public, anon;

grant execute on function app.shift_report(uuid) to authenticated, service_role;
grant execute on function app.open_shift(uuid, bigint) to authenticated, service_role;
grant execute on function app.record_cash_drop(uuid, bigint, text) to authenticated, service_role;
grant execute on function app.close_shift(uuid, bigint, text) to authenticated, service_role;
grant execute on function app.shift_desk(uuid) to authenticated, service_role;
grant execute on function app.save_expense_category(uuid, text, boolean) to authenticated, service_role;
grant execute on function app.save_expense_policy(bigint) to authenticated, service_role;
grant execute on function app.save_expense(uuid, bigint, text, uuid, uuid, text, text, date) to authenticated, service_role;
grant execute on function app.decide_expense(uuid, boolean) to authenticated, service_role;
grant execute on function app.attach_expense(uuid, text) to authenticated, service_role;
grant execute on function app.expense_directory() to authenticated, service_role;
grant execute on function app.clock_in(text, text, double precision, double precision) to authenticated, service_role;
grant execute on function app.clock_out(text, text, double precision, double precision) to authenticated, service_role;
grant execute on function app.correct_attendance(uuid, timestamptz, timestamptz, text) to authenticated, service_role;
grant execute on function app.attendance_month(integer, integer) to authenticated, service_role;
grant execute on function app.attendance_desk() to authenticated, service_role;
grant execute on function app.save_attendance_settings(text, double precision, double precision, integer) to authenticated, service_role;

insert into storage.buckets (id, name, public)
values ('expense-attachments', 'expense-attachments', false)
on conflict (id) do nothing;

drop policy if exists expense_attachments_select on storage.objects;
create policy expense_attachments_select on storage.objects
for select to authenticated
using (
  bucket_id = 'expense-attachments'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

drop policy if exists expense_attachments_insert on storage.objects;
create policy expense_attachments_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'expense-attachments'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

insert into public.expense_policies (restaurant_id, approval_limit_paise)
select seed.restaurant_id, seed.approval_limit_paise
from (
  values
    ('11111111-1111-4111-8111-111111111111'::uuid, 500000::bigint),
    ('22222222-2222-4222-8222-222222222222'::uuid, 500000::bigint)
) as seed (restaurant_id, approval_limit_paise)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
on conflict (restaurant_id) do nothing;

insert into public.expense_categories (id, restaurant_id, name)
select seed.id, seed.restaurant_id, seed.name
from (
  values
    ('11111111-1111-4111-8111-11111111e301'::uuid, '11111111-1111-4111-8111-111111111111'::uuid, 'Supplies'),
    ('22222222-2222-4222-8222-22222222e301'::uuid, '22222222-2222-4222-8222-222222222222'::uuid, 'Supplies')
) as seed (id, restaurant_id, name)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.attendance_settings (restaurant_id)
select r.id
from public.restaurants as r
where r.id in (
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222'
)
on conflict (restaurant_id) do nothing;

insert into public.shifts (
  id, restaurant_id, terminal_id, opened_by, closed_by, status,
  opening_cash_paise, counted_cash_paise, expected_cash_paise, variance_paise,
  handover_note, business_date, opened_at, closed_at
)
select
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then '11111111-1111-4111-8111-11111111e401'::uuid
    else '22222222-2222-4222-8222-22222222e401'::uuid
  end,
  till.restaurant_id,
  till.id,
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    else 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
  end,
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    else 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
  end,
  'closed',
  100,
  0,
  0,
  0,
  'Seed shift',
  '2026-11-24',
  '2026-11-24 04:00:00+00',
  '2026-11-24 16:00:00+00'
from public.terminals as till
where till.name in ('Harbour till', 'Test till')
on conflict (id) do nothing;

insert into public.cash_drops (
  id, restaurant_id, shift_id, amount_paise, note, actor_id, business_date
)
select
  case shift.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then '11111111-1111-4111-8111-11111111e501'::uuid
    else '22222222-2222-4222-8222-22222222e501'::uuid
  end,
  shift.restaurant_id,
  shift.id,
  100,
  'Seed drop',
  shift.opened_by,
  shift.business_date
from public.shifts as shift
where shift.id in (
  '11111111-1111-4111-8111-11111111e401',
  '22222222-2222-4222-8222-22222222e401'
)
on conflict (id) do nothing;

insert into public.expenses (
  id, restaurant_id, category_id, amount_paise, payment_mode, status,
  note, business_date, created_by, approved_by, approved_at
)
select
  seed.id,
  seed.restaurant_id,
  seed.category_id,
  seed.amount_paise,
  seed.payment_mode,
  seed.status,
  seed.note,
  seed.business_date,
  seed.created_by,
  seed.approved_by,
  seed.approved_at
from (
  values
    (
      '11111111-1111-4111-8111-11111111e601'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111e301'::uuid,
      100::bigint,
      'other'::public.payment_method,
      'approved'::public.expense_status,
      'Seed expense',
      date '2026-11-24',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid,
      timestamptz '2026-11-24 05:00:00+00'
    ),
    (
      '22222222-2222-4222-8222-22222222e601'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222e301'::uuid,
      100::bigint,
      'other'::public.payment_method,
      'approved'::public.expense_status,
      'Seed expense',
      date '2026-11-24',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid,
      timestamptz '2026-11-24 05:00:00+00'
    )
) as seed (id, restaurant_id, category_id, amount_paise, payment_mode, status, note, business_date, created_by, approved_by, approved_at)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.expense_categories as c where c.id = seed.category_id
  )
  and exists (
    select 1 from auth.users as u where u.id = seed.created_by
  )
on conflict (id) do nothing;

insert into public.attendance_entries (
  id, restaurant_id, user_id, method, clock_in_at, clock_out_at, business_date
)
select
  seed.id,
  seed.restaurant_id,
  seed.user_id,
  seed.method,
  seed.clock_in_at,
  seed.clock_out_at,
  seed.business_date
from (
  values
    (
      '11111111-1111-4111-8111-11111111e701'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid,
      'tap'::public.attendance_method,
      timestamptz '2026-11-24 04:00:00+00',
      timestamptz '2026-11-24 12:00:00+00',
      date '2026-11-24'
    ),
    (
      '22222222-2222-4222-8222-22222222e701'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid,
      'tap'::public.attendance_method,
      timestamptz '2026-11-24 04:00:00+00',
      timestamptz '2026-11-24 12:00:00+00',
      date '2026-11-24'
    )
) as seed (id, restaurant_id, user_id, method, clock_in_at, clock_out_at, business_date)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from auth.users as u where u.id = seed.user_id
  )
on conflict (id) do nothing;