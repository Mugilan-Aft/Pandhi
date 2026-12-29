-- >>> 20261124222200_loyalty_redeem_message.sql
-- A second settlement of the same bill must leave the existing redemption in place.
-- The refusal itself stays a short message for the register.

do $loyalty$
declare
  definition text;
begin
  definition := pg_catalog.replace(
    pg_catalog.pg_get_functiondef('app.apply_customer_settlement(uuid)'::regprocedure),
    E'\r',
    ''
  );
  definition := pg_catalog.replace(
    definition,
    'raise exception ''Not enough points have % need % paise % value %'',' || E'\n' ||
    '        app.loyalty_balance(saved_customer.id), redeemed_points, loyalty_paise, program.redeem_value_paise' || E'\n' ||
    '        using errcode = ''23514'';',
    'raise exception ''Not enough points'' using errcode = ''23514'';'
  );
  if pg_catalog.strpos(definition, 'Not enough points have') > 0
    or pg_catalog.strpos(definition, 'Not enough points'' using errcode') = 0
  then
    raise exception 'redemption message was not updated';
  end if;
  execute definition;
end;
$loyalty$;

-- >>> 20261125142334_shifts_attendance_expenses.sql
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