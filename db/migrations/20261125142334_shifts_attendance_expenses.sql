-- Shifts, attendance, and expenses.
-- Expected cash is opening cash plus captured cash payments on settled bills
-- for the shift, minus cash drops and approved cash expenses.
-- Variance is counted cash minus that expected cash. Both are stored when the
-- shift closes. A bill cannot become settled without an open shift.

create type public.shift_status as enum ('open', 'closed');
create type public.expense_status as enum ('pending', 'approved', 'rejected');
create type public.expense_recurrence as enum ('none', 'daily', 'weekly', 'monthly');
create type public.attendance_method as enum ('pin', 'tap');

create table public.shifts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  terminal_id uuid not null references public.terminals (id),
  opened_by uuid not null references auth.users (id),
  closed_by uuid references auth.users (id),
  status public.shift_status not null default 'open',
  opening_cash_paise bigint not null,
  counted_cash_paise bigint,
  expected_cash_paise bigint,
  variance_paise bigint,
  handover_note text,
  business_date date not null,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint shifts_opening_chk check (opening_cash_paise >= 0),
  constraint shifts_counted_chk check (counted_cash_paise is null or counted_cash_paise >= 0),
  constraint shifts_closed_chk check (
    status = 'open'
    or (
      counted_cash_paise is not null
      and expected_cash_paise is not null
      and variance_paise is not null
      and closed_at is not null
      and closed_by is not null
      and handover_note is not null
    )
  )
);

create index shifts_restaurant_id_idx on public.shifts (restaurant_id);
create unique index shifts_one_open_terminal_idx
  on public.shifts (terminal_id)
  where status = 'open';

create trigger shifts_touch
before update on public.shifts
for each row execute function app.touch_updated_at();

alter table public.bills
  add constraint bills_shift_id_fkey
  foreign key (shift_id) references public.shifts (id);

create table public.cash_drops (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  shift_id uuid not null references public.shifts (id),
  amount_paise bigint not null,
  note text,
  actor_id uuid not null references auth.users (id),
  business_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint cash_drops_amount_chk check (amount_paise > 0)
);

create index cash_drops_restaurant_id_idx on public.cash_drops (restaurant_id);
create index cash_drops_shift_id_idx on public.cash_drops (shift_id);

create trigger cash_drops_touch
before update on public.cash_drops
for each row execute function app.touch_updated_at();

create table public.expense_policies (
  restaurant_id uuid primary key references public.restaurants (id),
  approval_limit_paise bigint not null default 500000,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expense_policies_limit_chk check (approval_limit_paise >= 0)
);

create trigger expense_policies_touch
before update on public.expense_policies
for each row execute function app.touch_updated_at();

create table public.expense_categories (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expense_categories_name_unique unique (restaurant_id, name)
);

create index expense_categories_restaurant_id_idx on public.expense_categories (restaurant_id);

create trigger expense_categories_touch
before update on public.expense_categories
for each row execute function app.touch_updated_at();

create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  shift_id uuid references public.shifts (id),
  category_id uuid not null references public.expense_categories (id),
  vendor_id uuid references public.vendors (id),
  amount_paise bigint not null,
  payment_mode public.payment_method not null,
  status public.expense_status not null default 'pending',
  note text,
  attachment_path text,
  recurrence public.expense_recurrence not null default 'none',
  next_due_on date,
  recurrence_source_id uuid references public.expenses (id),
  is_template boolean not null default false,
  business_date date not null,
  created_by uuid not null references auth.users (id),
  approved_by uuid references auth.users (id),
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expenses_amount_chk check (amount_paise > 0),
  constraint expenses_mode_chk check (payment_mode in ('cash', 'card', 'upi', 'other')),
  constraint expenses_template_chk check (
    (is_template and recurrence <> 'none' and next_due_on is not null and shift_id is null)
    or (not is_template and recurrence = 'none')
  )
);

create index expenses_restaurant_id_idx on public.expenses (restaurant_id);
create index expenses_shift_id_idx on public.expenses (shift_id);

create trigger expenses_touch
before update on public.expenses
for each row execute function app.touch_updated_at();

create table public.attendance_settings (
  restaurant_id uuid primary key references public.restaurants (id),
  allowed_cidrs cidr[] not null default '{}',
  latitude double precision,
  longitude double precision,
  radius_metres integer,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint attendance_settings_radius_chk check (radius_metres is null or radius_metres > 0),
  constraint attendance_settings_geo_chk check (
    (latitude is null and longitude is null and radius_metres is null)
    or (latitude is not null and longitude is not null and radius_metres is not null)
  )
);

create trigger attendance_settings_touch
before update on public.attendance_settings
for each row execute function app.touch_updated_at();

create table public.attendance_entries (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  user_id uuid not null references auth.users (id),
  method public.attendance_method not null,
  clock_in_at timestamptz not null default now(),
  clock_out_at timestamptz,
  clock_in_ip inet,
  clock_out_ip inet,
  business_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint attendance_entries_order_chk check (clock_out_at is null or clock_out_at >= clock_in_at)
);

create index attendance_entries_restaurant_id_idx on public.attendance_entries (restaurant_id);
create unique index attendance_entries_one_open_idx
  on public.attendance_entries (user_id)
  where clock_out_at is null;

create trigger attendance_entries_touch
before update on public.attendance_entries
for each row execute function app.touch_updated_at();

create table public.attendance_corrections (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  entry_id uuid not null references public.attendance_entries (id),
  before jsonb not null,
  after jsonb not null,
  reason text not null,
  actor_id uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index attendance_corrections_restaurant_id_idx
  on public.attendance_corrections (restaurant_id);

create trigger attendance_corrections_touch
before update on public.attendance_corrections
for each row execute function app.touch_updated_at();

alter table public.shifts enable row level security;
alter table public.cash_drops enable row level security;
alter table public.expense_policies enable row level security;
alter table public.expense_categories enable row level security;
alter table public.expenses enable row level security;
alter table public.attendance_settings enable row level security;
alter table public.attendance_entries enable row level security;
alter table public.attendance_corrections enable row level security;

alter table public.shifts force row level security;
alter table public.cash_drops force row level security;
alter table public.expense_policies force row level security;
alter table public.expense_categories force row level security;
alter table public.expenses force row level security;
alter table public.attendance_settings force row level security;
alter table public.attendance_entries force row level security;
alter table public.attendance_corrections force row level security;

grant select on table
  public.shifts,
  public.cash_drops,
  public.expense_policies,
  public.expense_categories,
  public.expenses,
  public.attendance_settings,
  public.attendance_entries,
  public.attendance_corrections
to authenticated;

revoke all on table
  public.shifts,
  public.cash_drops,
  public.expense_policies,
  public.expense_categories,
  public.expenses,
  public.attendance_settings,
  public.attendance_entries,
  public.attendance_corrections
from anon, public;

create policy tenant_read on public.shifts
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.cash_drops
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.expense_policies
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.expense_categories
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.expenses
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.attendance_settings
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

create policy tenant_read on public.attendance_entries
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

create policy tenant_read on public.attendance_corrections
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

create or replace function app.expected_cash(p_shift_id uuid)
returns bigint
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  saved public.shifts%rowtype;
  cash_paid bigint;
  dropped bigint;
  spent bigint;
begin
  select * into saved
  from public.shifts
  where id = p_shift_id;
  if saved.id is null then
    raise exception 'Shift was not found' using errcode = 'P0002';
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
  return saved.opening_cash_paise + cash_paid - dropped - spent;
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
  return jsonb_build_object(
    'shiftId', saved.id,
    'terminalId', saved.terminal_id,
    'terminalName', till.name,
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
    'handoverNote', saved.handover_note
  );
end;
$$;

create or replace function app.open_shift(p_terminal_id uuid, p_opening_cash_paise bigint)
returns jsonb
language plpgsql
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
  insert into public.shifts (
    restaurant_id, terminal_id, opened_by, opening_cash_paise, business_date
  )
  values (
    actor.restaurant_id,
    p_terminal_id,
    actor.user_id,
    p_opening_cash_paise,
    app.restaurant_today(actor.restaurant_id)
  )
  returning id into opened;
  return app.shift_report(opened);
end;
$$;

create or replace function app.record_cash_drop(
  p_shift_id uuid,
  p_amount_paise bigint,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.shifts%rowtype;
  clean_note text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'Enter the cash removed from the drawer' using errcode = '23514';
  end if;
  select * into saved
  from public.shifts
  where id = p_shift_id
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null or saved.status <> 'open' then
    raise exception 'Cash can leave an open shift only' using errcode = '42501';
  end if;
  clean_note := nullif(left(btrim(coalesce(p_note, '')), 200), '');
  insert into public.cash_drops (
    restaurant_id, shift_id, amount_paise, note, actor_id, business_date
  )
  values (
    actor.restaurant_id,
    saved.id,
    p_amount_paise,
    clean_note,
    actor.user_id,
    saved.business_date
  );
  return app.shift_report(saved.id);
end;
$$;

create or replace function app.close_shift(
  p_shift_id uuid,
  p_counted_cash_paise bigint,
  p_handover_note text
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
  if clean_note is null then
    raise exception 'Enter a handover note' using errcode = '23514';
  end if;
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
  perform app.materialise_recurring_expenses();
  expected := app.expected_cash(saved.id);
  variance := p_counted_cash_paise - expected;
  update public.shifts
  set
    status = 'closed',
    counted_cash_paise = p_counted_cash_paise,
    expected_cash_paise = expected,
    variance_paise = variance,
    handover_note = clean_note,
    closed_by = actor.user_id,
    closed_at = pg_catalog.now()
  where id = saved.id;
  return app.shift_report(saved.id);
end;
$$;

create or replace function app.open_shift_id(p_bill_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  saved public.bills%rowtype;
  opened public.shifts%rowtype;
  opened_count integer;
begin
  select * into saved from public.bills where id = p_bill_id;
  if saved.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if saved.terminal_id is not null then
    select * into opened
    from public.shifts
    where restaurant_id = saved.restaurant_id
      and terminal_id = saved.terminal_id
      and status = 'open';
  else
    select count(*) into opened_count
    from public.shifts
    where restaurant_id = saved.restaurant_id
      and status = 'open'
      and opened_by = (select auth.uid());
    if opened_count = 1 then
      select * into opened
      from public.shifts
      where restaurant_id = saved.restaurant_id
        and status = 'open'
        and opened_by = (select auth.uid());
    end if;
  end if;
  if opened.id is null then
    raise exception 'Open a shift before settling' using errcode = '42501';
  end if;
  if saved.shift_id is not null and saved.shift_id is distinct from opened.id then
    raise exception 'This bill belongs to another shift' using errcode = '42501';
  end if;
  return opened.id;
end;
$$;

create or replace function app.settle_if_covered(p_bill_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting bigint;
  previous text;
  opened_shift uuid;
begin
  select * into bill
  from public.bills
  where id = p_bill_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status = 'settled' then
    return true;
  end if;
  if bill.status <> 'open' then
    return false;
  end if;
  select
    coalesce(sum(amount_paise) filter (where status = 'captured'), 0),
    count(*) filter (where status = 'pending')
  into captured, waiting
  from public.payments
  where bill_id = bill.id;
  if waiting > 0 or captured <> bill.total_paise then
    return false;
  end if;
  opened_shift := app.open_shift_id(bill.id);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set
    status = 'settled',
    settled_by = coalesce((select auth.uid()), bill.created_by),
    shift_id = opened_shift
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    bill.restaurant_id,
    bill.id,
    coalesce((select auth.uid()), bill.created_by),
    'settled',
    jsonb_build_object('status', 'open', 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', 'settled',
      'total_paise', bill.total_paise,
      'paid_paise', captured,
      'shift_id', opened_shift
    )
  );
  perform app.post_bill_stock(bill.id);
  perform app.apply_customer_settlement(bill.id);
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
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

create or replace function app.expense_status_for(
  p_restaurant_id uuid,
  p_amount_paise bigint
)
returns public.expense_status
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_amount_paise > coalesce(
      (select policy.approval_limit_paise
       from public.expense_policies as policy
       where policy.restaurant_id = p_restaurant_id),
      0
    ) then 'pending'::public.expense_status
    else 'approved'::public.expense_status
  end;
$$;

create or replace function app.materialise_recurring_expenses()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  template public.expenses%rowtype;
  today date;
  guard integer := 0;
  next_on date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  today := app.restaurant_today(actor.restaurant_id);
  for template in
    select *
    from public.expenses
    where restaurant_id = actor.restaurant_id
      and is_template
      and status = 'approved'
      and next_due_on <= today
    for update
  loop
    guard := 0;
    while template.next_due_on <= today and guard < 24 loop
      guard := guard + 1;
      insert into public.expenses (
        restaurant_id, category_id, vendor_id, amount_paise, payment_mode, status,
        note, recurrence, is_template, recurrence_source_id, business_date, created_by
      )
      values (
        template.restaurant_id,
        template.category_id,
        template.vendor_id,
        template.amount_paise,
        template.payment_mode,
        app.expense_status_for(template.restaurant_id, template.amount_paise),
        template.note,
        'none',
        false,
        template.id,
        template.next_due_on,
        template.created_by
      );
      next_on := case template.recurrence
        when 'daily' then template.next_due_on + 1
        when 'weekly' then template.next_due_on + 7
        else (template.next_due_on + interval '1 month')::date
      end;
      update public.expenses
      set next_due_on = next_on
      where id = template.id;
      template.next_due_on := next_on;
    end loop;
  end loop;
end;
$$;

create or replace function app.save_expense_category(
  p_category_id uuid,
  p_name text,
  p_active boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_name text;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  clean_name := nullif(left(btrim(coalesce(p_name, '')), 80), '');
  if clean_name is null then
    raise exception 'Enter a category name' using errcode = '23514';
  end if;
  if p_category_id is null then
    insert into public.expense_categories (restaurant_id, name, active)
    values (actor.restaurant_id, clean_name, coalesce(p_active, true))
    returning id into saved;
  else
    update public.expense_categories
    set name = clean_name, active = coalesce(p_active, true)
    where id = p_category_id
      and restaurant_id = actor.restaurant_id
    returning id into saved;
    if saved is null then
      raise exception 'Category was not found' using errcode = 'P0002';
    end if;
  end if;
  return jsonb_build_object('categoryId', saved);
end;
$$;

create or replace function app.save_expense_policy(p_approval_limit_paise bigint)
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
    'manager'::public.staff_role
  );
  if p_approval_limit_paise is null or p_approval_limit_paise < 0 then
    raise exception 'Enter the approval limit' using errcode = '23514';
  end if;
  insert into public.expense_policies (restaurant_id, approval_limit_paise)
  values (actor.restaurant_id, p_approval_limit_paise)
  on conflict (restaurant_id) do update
  set approval_limit_paise = excluded.approval_limit_paise;
  return jsonb_build_object('approvalLimitPaise', p_approval_limit_paise);
end;
$$;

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

insert into public.attendance_corrections (
  id, restaurant_id, entry_id, before, after, reason, actor_id
)
select
  seed.id,
  seed.restaurant_id,
  seed.entry_id,
  seed.before,
  seed.after,
  seed.reason,
  seed.actor_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111e801'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111e701'::uuid,
      '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      'Seed correction',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222e801'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222e701'::uuid,
      '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      'Seed correction',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, entry_id, before, after, reason, actor_id)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.attendance_entries as e where e.id = seed.entry_id
  )
  and exists (
    select 1 from auth.users as u where u.id = seed.actor_id
  )
on conflict (id) do nothing;

notify pgrst, 'reload schema';
