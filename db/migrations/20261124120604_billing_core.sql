-- Billing core. Money is integer paise and is computed only in this migration's functions.
-- Callers send item ids and quantities. Prices and tax rates are snapshotted from the menu.

create type public.bill_status as enum ('draft', 'open', 'settled', 'void', 'returned');

create type public.payment_method as enum (
  'cash',
  'card',
  'upi',
  'wallet',
  'loyalty',
  'other'
);

create type public.payment_status as enum ('pending', 'captured', 'failed', 'void');

create type public.bill_line_kind as enum ('item', 'service', 'packaging', 'round_off');

create type public.gst_mode as enum ('cgst_sgst', 'igst');

create type public.bill_series as enum ('restaurant', 'terminal');

alter table public.restaurants
add column gst_mode public.gst_mode not null default 'cgst_sgst',
add column service_charge_bp integer not null default 0,
add column packaging_charge_paise bigint not null default 0,
add column bill_series public.bill_series not null default 'restaurant',
add constraint restaurants_service_charge_chk check (
  service_charge_bp between 0 and 10000
),
add constraint restaurants_packaging_chk check (packaging_charge_paise >= 0);

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Customer',
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index customers_restaurant_id_idx on public.customers (restaurant_id);

create trigger customers_touch_updated_at
before update on public.customers
for each row execute function app.touch_updated_at();

-- Sentinel terminal_id 00000000-0000-0000-0000-000000000000 is the restaurant-wide series.
-- A real terminal id is its own gapless series. Null is not used, because unique treats nulls as distinct.
create table public.bill_counters (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  fy text not null default '0000-00',
  terminal_id uuid not null default '00000000-0000-0000-0000-000000000000',
  last_number bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_counters_series_unique unique (restaurant_id, fy, terminal_id),
  constraint bill_counters_last_number_chk check (last_number >= 0)
);

create index bill_counters_restaurant_id_idx on public.bill_counters (restaurant_id);

create trigger bill_counters_touch_updated_at
before update on public.bill_counters
for each row execute function app.touch_updated_at();

create table public.bills (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_no text not null,
  fy text not null,
  order_type public.order_type not null,
  table_id uuid references public.dining_tables (id),
  customer_id uuid references public.customers (id),
  status public.bill_status not null default 'open',
  subtotal_paise bigint not null default 0,
  discount_paise bigint not null default 0,
  tax_breakup jsonb not null default '{}'::jsonb,
  round_off_paise bigint not null default 0,
  total_paise bigint not null default 0,
  shift_id uuid,
  terminal_id uuid references public.terminals (id),
  business_date date not null,
  discount_rule_ids uuid[] not null default '{}',
  created_by uuid not null references auth.users (id),
  settled_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bills_bill_no_unique unique (restaurant_id, bill_no),
  constraint bills_money_chk check (
    subtotal_paise >= 0
    and discount_paise >= 0
    and discount_paise <= subtotal_paise
    and total_paise >= 0
    and round_off_paise between -49 and 50
  )
);

create index bills_restaurant_id_idx on public.bills (restaurant_id);
create index bills_restaurant_status_idx on public.bills (restaurant_id, status);

create trigger bills_touch_updated_at
before update on public.bills
for each row execute function app.touch_updated_at();

create table public.bill_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  kind public.bill_line_kind not null default 'item',
  menu_item_id uuid references public.menu_items (id),
  variant_id uuid references public.menu_item_variants (id),
  category_id uuid references public.menu_categories (id),
  item_name text not null default '',
  variant_name text not null default '',
  addon_snapshot jsonb not null default '[]'::jsonb,
  qty integer not null default 1,
  unit_price_paise bigint not null default 0,
  tax_rate_bp integer not null default 0,
  tax_inclusive boolean not null default false,
  line_discount_paise bigint not null default 0,
  tax_paise bigint not null default 0,
  line_total_paise bigint not null default 0,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_lines_amounts_chk check (
    qty > 0
    and tax_rate_bp between 0 and 10000
    and (
      kind = 'round_off'
      or (
        unit_price_paise >= 0
        and line_discount_paise >= 0
        and tax_paise >= 0
        and line_total_paise >= 0
      )
    )
  )
);

create index bill_lines_restaurant_id_idx on public.bill_lines (restaurant_id);
create index bill_lines_bill_id_idx on public.bill_lines (bill_id);

create trigger bill_lines_touch_updated_at
before update on public.bill_lines
for each row execute function app.touch_updated_at();

alter table public.payments
add column bill_id uuid references public.bills (id),
add column method public.payment_method not null default 'other',
add column reference text,
add column status public.payment_status not null default 'captured';

create index payments_bill_id_idx on public.payments (bill_id);

create table public.bill_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  actor_id uuid not null references auth.users (id),
  action text not null,
  before jsonb,
  after jsonb,
  reason text,
  at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index bill_events_restaurant_id_idx on public.bill_events (restaurant_id);
create index bill_events_bill_id_idx on public.bill_events (bill_id);

create trigger bill_events_touch_updated_at
before update on public.bill_events
for each row execute function app.touch_updated_at();

-- Direct writes are rejected even when row security is bypassed.
-- Billing functions set app.bill_write for the statements they own, then clear it.
create or replace function app.guard_financial_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on' then
    raise exception 'Bills are changed only through billing functions'
      using errcode = '42501';
  end if;

  -- Nested so a shared trigger never casts another table's status to this enum.
  if tg_op = 'UPDATE' and tg_table_name = 'bills' then
    if old.status::text in ('settled', 'void', 'returned')
      and (
        new.subtotal_paise is distinct from old.subtotal_paise
        or new.discount_paise is distinct from old.discount_paise
        or new.tax_breakup is distinct from old.tax_breakup
        or new.round_off_paise is distinct from old.round_off_paise
        or new.total_paise is distinct from old.total_paise
        or new.bill_no is distinct from old.bill_no
        or new.fy is distinct from old.fy
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'bill_lines' and tg_op in ('UPDATE', 'DELETE') then
    if exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text <> 'open'
    ) then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'payments' and tg_op = 'UPDATE' then
    if old.bill_id is not null
      and exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      )
      and (
        new.amount_paise is distinct from old.amount_paise
        or new.method::text is distinct from old.method::text
        or new.status::text is distinct from old.status::text
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

create trigger guard_financial_write
before insert or update or delete on public.bills
for each row execute function app.guard_financial_write();

create trigger guard_financial_write
before insert or update or delete on public.bill_lines
for each row execute function app.guard_financial_write();

create trigger guard_financial_write
before insert or update or delete on public.payments
for each row execute function app.guard_financial_write();

create trigger guard_financial_write
before insert or update or delete on public.bill_events
for each row execute function app.guard_financial_write();

create trigger guard_financial_write
before insert or update or delete on public.bill_counters
for each row execute function app.guard_financial_write();

alter table public.customers enable row level security;
alter table public.bill_counters enable row level security;
alter table public.bills enable row level security;
alter table public.bill_lines enable row level security;
alter table public.bill_events enable row level security;

alter table public.customers force row level security;
alter table public.bill_counters force row level security;
alter table public.bills force row level security;
alter table public.bill_lines force row level security;
alter table public.bill_events force row level security;

-- No insert, update, or delete policy. Authenticated grants stay so a denied
-- update or delete affects zero rows, and a denied insert raises 42501.
drop policy tenant_isolation on public.payments;

create policy tenant_read on public.payments
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy tenant_read on public.customers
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

create policy tenant_read on public.bill_counters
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

create policy tenant_read on public.bills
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

create policy tenant_read on public.bill_lines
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

create policy tenant_read on public.bill_events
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

grant select, insert, update, delete on table
  public.customers,
  public.bill_counters,
  public.bills,
  public.bill_lines,
  public.bill_events
to authenticated;

grant select on table
  public.customers,
  public.bill_counters,
  public.bills,
  public.bill_lines,
  public.bill_events
to service_role;

revoke all on table
  public.customers,
  public.bill_counters,
  public.bills,
  public.bill_lines,
  public.bill_events
from anon, public;

revoke insert, update, delete on table public.payments from service_role;

create or replace function app.round_div(p_numerator bigint, p_denominator bigint)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select case
    when p_denominator is null or p_denominator <= 0 then null
    when p_numerator >= 0 then (p_numerator + p_denominator / 2) / p_denominator
    else - ((-p_numerator + p_denominator / 2) / p_denominator)
  end;
$$;

-- Indian financial year, April through March, in the restaurant's timezone.
create or replace function app.financial_year(p_at timestamptz, p_timezone text)
returns text
language sql
stable
set search_path = ''
as $$
  select
    case
      when pg_catalog.date_part('month', p_at at time zone p_timezone) >= 4
        then pg_catalog.date_part('year', p_at at time zone p_timezone)::integer
      else pg_catalog.date_part('year', p_at at time zone p_timezone)::integer - 1
    end::text
    || '-'
    || pg_catalog.lpad(
      (
        (
          case
            when pg_catalog.date_part('month', p_at at time zone p_timezone) >= 4
              then pg_catalog.date_part('year', p_at at time zone p_timezone)::integer
            else pg_catalog.date_part('year', p_at at time zone p_timezone)::integer - 1
          end + 1
        ) % 100
      )::text,
      2,
      '0'
    );
$$;

create or replace function app.billing_actor(variadic p_roles public.staff_role[])
returns public.staff
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  select * into actor
  from public.staff
  where user_id = (select auth.uid())
    and active;
  if actor.id is null or not (actor.role = any (p_roles)) then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  return actor;
end;
$$;

create or replace function app.menu_price_paise(
  p_restaurant_id uuid,
  p_order_type public.order_type,
  p_variant_id uuid,
  p_addon_id uuid,
  p_base_paise bigint
)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select pli.price_paise
      from public.price_list_items as pli
      join public.price_lists as pl on pl.id = pli.price_list_id
      where pl.restaurant_id = p_restaurant_id
        and pli.restaurant_id = p_restaurant_id
        and pl.order_type = p_order_type
        and pl.active
        and pli.variant_id is not distinct from p_variant_id
        and pli.addon_id is not distinct from p_addon_id
      limit 1
    ),
    p_base_paise
  );
$$;

create or replace function app.with_bill_write(p_previous text)
returns text
language plpgsql
set search_path = ''
as $$
begin
  perform set_config('app.bill_write', 'on', true);
  return coalesce(nullif(p_previous, ''), 'off');
end;
$$;

create or replace function app.restore_bill_write(p_previous text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform set_config('app.bill_write', coalesce(nullif(p_previous, ''), 'off'), true);
end;
$$;

create or replace function app.allocate_bill_no(
  p_restaurant_id uuid,
  p_terminal_id uuid,
  p_at timestamptz
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant public.restaurants%rowtype;
  series_terminal uuid;
  year_label text;
  next_number bigint;
  previous text;
begin
  select * into restaurant
  from public.restaurants
  where id = p_restaurant_id;
  if restaurant.id is null then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;
  if restaurant.bill_series = 'terminal' then
    if p_terminal_id is null then
      raise exception 'A terminal is required for this bill series' using errcode = '23502';
    end if;
    if not exists (
      select 1
      from public.terminals
      where id = p_terminal_id
        and restaurant_id = p_restaurant_id
    ) then
      raise exception 'Terminal was not found' using errcode = 'P0002';
    end if;
    series_terminal := p_terminal_id;
  else
    series_terminal := '00000000-0000-0000-0000-000000000000';
  end if;

  year_label := app.financial_year(p_at, restaurant.timezone);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_counters as counter (restaurant_id, fy, terminal_id, last_number)
  values (p_restaurant_id, year_label, series_terminal, 0)
  on conflict (restaurant_id, fy, terminal_id) do nothing;

  select counter.last_number into next_number
  from public.bill_counters as counter
  where counter.restaurant_id = p_restaurant_id
    and counter.fy = year_label
    and counter.terminal_id = series_terminal
  for update;

  next_number := next_number + 1;
  update public.bill_counters as counter
  set last_number = next_number
  where counter.restaurant_id = p_restaurant_id
    and counter.fy = year_label
    and counter.terminal_id = series_terminal;
  perform app.restore_bill_write(previous);

  if restaurant.invoice_prefix is null or btrim(restaurant.invoice_prefix) = '' then
    raise exception 'Invoice prefix is required' using errcode = '23514';
  end if;
  return btrim(restaurant.invoice_prefix)
    || '/'
    || year_label
    || '/'
    || pg_catalog.lpad(next_number::text, 6, '0');
end;
$$;

-- Prices come from the price list. unit_price and line_total on the payload are ignored.
create or replace function app.snapshot_lines(
  p_restaurant_id uuid,
  p_order_type public.order_type,
  p_lines jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  request jsonb;
  variant public.menu_item_variants%rowtype;
  item public.menu_items%rowtype;
  addon public.addons%rowtype;
  addon_id uuid;
  addon_ids uuid[] := '{}';
  seen_addons uuid[] := '{}';
  addon_snapshot jsonb;
  addon_unit bigint;
  addon_price bigint;
  group_row record;
  selected integer;
  qty integer;
  snapshots jsonb := '[]'::jsonb;
begin
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;

  for request in select value from jsonb_array_elements(p_lines)
  loop
    if jsonb_typeof(request) <> 'object'
      or coalesce(request->>'variant_id', '') !~* '^[0-9a-f-]{36}$'
      or coalesce(request->>'qty', '') !~ '^[1-9][0-9]*$'
    then
      raise exception 'Each line needs a variant and a whole-number quantity'
        using errcode = '22023';
    end if;
    qty := (request->>'qty')::integer;
    if qty > 999 then
      raise exception 'Quantity is too large' using errcode = '22023';
    end if;

    select * into variant
    from public.menu_item_variants
    where id = (request->>'variant_id')::uuid
      and restaurant_id = p_restaurant_id
      and active;
    if variant.id is null then
      raise exception 'Variant was not found' using errcode = 'P0002';
    end if;
    select * into item
    from public.menu_items
    where id = variant.item_id
      and restaurant_id = p_restaurant_id
      and active
      and available;
    if item.id is null then
      raise exception 'Item is not available' using errcode = 'P0002';
    end if;

    addon_ids := '{}';
    seen_addons := '{}';
    addon_snapshot := '[]'::jsonb;
    addon_unit := 0;
    if request ? 'addon_ids' and jsonb_typeof(request->'addon_ids') <> 'array' then
      raise exception 'Add-ons must be a list' using errcode = '22023';
    end if;
    for addon_id in
      select (value #>> '{}')::uuid
      from jsonb_array_elements(coalesce(request->'addon_ids', '[]'::jsonb))
    loop
      if addon_id = any (seen_addons) then
        raise exception 'An add-on was repeated' using errcode = '22023';
      end if;
      seen_addons := seen_addons || addon_id;
      select * into addon
      from public.addons
      where id = addon_id
        and restaurant_id = p_restaurant_id
        and active;
      if addon.id is null or not exists (
        select 1
        from public.addon_groups as addon_group
        where addon_group.id = addon.group_id
          and addon_group.item_id = item.id
          and addon_group.restaurant_id = p_restaurant_id
          and addon_group.active
      ) then
        raise exception 'Add-on was not found on this item' using errcode = 'P0002';
      end if;
      addon_price := app.menu_price_paise(
        p_restaurant_id, p_order_type, null, addon.id, addon.price_paise
      );
      addon_unit := addon_unit + addon_price;
      addon_ids := addon_ids || addon.group_id;
      addon_snapshot := addon_snapshot || jsonb_build_array(
        jsonb_build_object(
          'addon_id', addon.id,
          'name', addon.name,
          'unit_price_paise', addon_price
        )
      );
    end loop;

    for group_row in
      select id, min_select, max_select
      from public.addon_groups
      where item_id = item.id
        and restaurant_id = p_restaurant_id
        and active
    loop
      selected := (
        select count(*)
        from unnest(addon_ids) as chosen (group_id)
        where chosen.group_id = group_row.id
      );
      if selected < group_row.min_select or selected > group_row.max_select then
        raise exception 'Add-on selection does not match the group' using errcode = '23514';
      end if;
    end loop;

    snapshots := snapshots || jsonb_build_array(
      jsonb_build_object(
        'menu_item_id', item.id,
        'variant_id', variant.id,
        'category_id', item.category_id,
        'item_name', item.name,
        'variant_name', variant.name,
        'addon_snapshot', addon_snapshot,
        'qty', qty,
        'unit_price_paise', app.menu_price_paise(
          p_restaurant_id, p_order_type, variant.id, null, variant.price_paise
        ),
        'addon_unit_paise', addon_unit,
        'tax_rate_bp', item.tax_rate_bp,
        'tax_inclusive', item.tax_inclusive
      )
    );
  end loop;
  return snapshots;
end;
$$;

create or replace function app.compose_bill(
  p_restaurant_id uuid,
  p_role public.staff_role,
  p_item_lines jsonb,
  p_discount_ids uuid[]
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  lines jsonb := '[]'::jsonb;
  line jsonb;
  index integer;
  gross bigint;
  pre_tax bigint;
  rate integer;
  subtotal bigint := 0;
  rule public.discount_rules%rowtype;
  rule_id uuid;
  base bigint;
  disc bigint;
  share bigint;
  remaining bigint;
  match_count integer;
  seen integer;
  discount bigint := 0;
  taxable bigint;
  tax bigint;
  tax_sum bigint := 0;
  items_total bigint := 0;
  service bigint;
  packaging bigint;
  exact bigint;
  remainder bigint;
  round_off bigint;
  cgst bigint;
  sgst bigint;
  igst bigint;
  mode public.gst_mode;
  service_bp integer;
  output_lines jsonb := '[]'::jsonb;
  sort_order integer := 0;
begin
  if p_item_lines is null or jsonb_typeof(p_item_lines) <> 'array' or jsonb_array_length(p_item_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;

  for line in select value from jsonb_array_elements(p_item_lines)
  loop
    gross := (
      (line->>'unit_price_paise')::bigint + coalesce((line->>'addon_unit_paise')::bigint, 0)
    ) * (line->>'qty')::integer;
    rate := (line->>'tax_rate_bp')::integer;
    if coalesce((line->>'tax_inclusive')::boolean, false) then
      pre_tax := gross - app.round_div(gross * rate, 10000 + rate);
    else
      pre_tax := gross;
    end if;
    line := line || jsonb_build_object('pre_tax_paise', pre_tax, 'line_discount_paise', 0);
    lines := lines || jsonb_build_array(line);
    subtotal := subtotal + pre_tax;
  end loop;

  foreach rule_id in array coalesce(p_discount_ids, '{}'::uuid[])
  loop
    select * into rule
    from public.discount_rules
    where id = rule_id
      and restaurant_id = p_restaurant_id
      and active;
    if rule.id is null then
      raise exception 'Discount was not found' using errcode = 'P0002';
    end if;

    base := 0;
    match_count := 0;
    for index in 0 .. jsonb_array_length(lines) - 1
    loop
      line := lines -> index;
      if rule.scope = 'bill'
        or (rule.scope = 'item' and (line->>'menu_item_id')::uuid = rule.menu_item_id)
        or (rule.scope = 'category' and (line->>'category_id')::uuid is not distinct from rule.category_id)
      then
        base := base + (line->>'pre_tax_paise')::bigint;
        match_count := match_count + 1;
      end if;
    end loop;
    if rule.scope <> 'bill' and match_count = 0 then
      raise exception 'Discount does not apply to these items' using errcode = 'P0002';
    end if;
    disc := app.discount_paise(rule.id, base, p_role);
    if disc <= 0 then
      continue;
    end if;

    remaining := disc;
    seen := 0;
    for index in 0 .. jsonb_array_length(lines) - 1
    loop
      line := lines -> index;
      if not (
        rule.scope = 'bill'
        or (rule.scope = 'item' and (line->>'menu_item_id')::uuid = rule.menu_item_id)
        or (rule.scope = 'category' and (line->>'category_id')::uuid is not distinct from rule.category_id)
      ) then
        continue;
      end if;
      seen := seen + 1;
      if seen = match_count then
        share := remaining;
      else
        share := (disc * (line->>'pre_tax_paise')::bigint) / base;
        remaining := remaining - share;
      end if;
      line := jsonb_set(
        line,
        '{line_discount_paise}',
        to_jsonb((line->>'line_discount_paise')::bigint + share)
      );
      lines := jsonb_set(lines, array[index::text], line);
    end loop;
  end loop;

  discount := 0;
  for index in 0 .. jsonb_array_length(lines) - 1
  loop
    discount := discount + (lines -> index ->> 'line_discount_paise')::bigint;
  end loop;
  if discount > subtotal then
    remaining := discount - subtotal;
    for index in reverse jsonb_array_length(lines) - 1 .. 0
    loop
      exit when remaining <= 0;
      line := lines -> index;
      share := least(remaining, (line->>'line_discount_paise')::bigint);
      line := jsonb_set(
        line,
        '{line_discount_paise}',
        to_jsonb((line->>'line_discount_paise')::bigint - share)
      );
      lines := jsonb_set(lines, array[index::text], line);
      remaining := remaining - share;
    end loop;
    discount := subtotal;
  end if;

  for index in 0 .. jsonb_array_length(lines) - 1
  loop
    line := lines -> index;
    taxable := (line->>'pre_tax_paise')::bigint - (line->>'line_discount_paise')::bigint;
    rate := (line->>'tax_rate_bp')::integer;
    tax := app.round_div(taxable * rate, 10000);
    line := line || jsonb_build_object('tax_paise', tax, 'line_total_paise', taxable + tax);
    lines := jsonb_set(lines, array[index::text], line);
    tax_sum := tax_sum + tax;
    items_total := items_total + taxable + tax;
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'id', line->'id',
        'kind', 'item',
        'menu_item_id', line->'menu_item_id',
        'variant_id', line->'variant_id',
        'category_id', line->'category_id',
        'item_name', line->>'item_name',
        'variant_name', line->>'variant_name',
        'addon_snapshot', line->'addon_snapshot',
        'qty', (line->>'qty')::integer,
        'unit_price_paise', (line->>'unit_price_paise')::bigint,
        'tax_rate_bp', rate,
        'tax_inclusive', coalesce((line->>'tax_inclusive')::boolean, false),
        'line_discount_paise', (line->>'line_discount_paise')::bigint,
        'tax_paise', tax,
        'line_total_paise', taxable + tax,
        'sort_order', sort_order
      )
    );
  end loop;

  select restaurant.service_charge_bp, restaurant.packaging_charge_paise, restaurant.gst_mode
  into service_bp, packaging, mode
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
  service := app.round_div((subtotal - discount) * service_bp, 10000);

  if service > 0 then
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'kind', 'service',
        'item_name', 'Service charge',
        'variant_name', '',
        'addon_snapshot', '[]'::jsonb,
        'qty', 1,
        'unit_price_paise', service,
        'tax_rate_bp', 0,
        'tax_inclusive', false,
        'line_discount_paise', 0,
        'tax_paise', 0,
        'line_total_paise', service,
        'sort_order', sort_order
      )
    );
  end if;
  if packaging > 0 then
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'kind', 'packaging',
        'item_name', 'Packaging',
        'variant_name', '',
        'addon_snapshot', '[]'::jsonb,
        'qty', 1,
        'unit_price_paise', packaging,
        'tax_rate_bp', 0,
        'tax_inclusive', false,
        'line_discount_paise', 0,
        'tax_paise', 0,
        'line_total_paise', packaging,
        'sort_order', sort_order
      )
    );
  end if;

  exact := items_total + service + packaging;
  remainder := exact % 100;
  if remainder >= 50 then
    round_off := 100 - remainder;
  else
    round_off := -remainder;
  end if;
  sort_order := sort_order + 1;
  output_lines := output_lines || jsonb_build_array(
    jsonb_build_object(
      'kind', 'round_off',
      'item_name', 'Round off',
      'variant_name', '',
      'addon_snapshot', '[]'::jsonb,
      'qty', 1,
      'unit_price_paise', round_off,
      'tax_rate_bp', 0,
      'tax_inclusive', false,
      'line_discount_paise', 0,
      'tax_paise', 0,
      'line_total_paise', round_off,
      'sort_order', sort_order
    )
  );

  if mode = 'igst' then
    igst := tax_sum;
    cgst := 0;
    sgst := 0;
  else
    cgst := tax_sum / 2;
    sgst := tax_sum - cgst;
    igst := 0;
  end if;

  return jsonb_build_object(
    'subtotal_paise', subtotal,
    'discount_paise', discount,
    'tax_breakup', jsonb_build_object(
      'taxable_paise', subtotal - discount,
      'cgst_paise', cgst,
      'sgst_paise', sgst,
      'igst_paise', igst,
      'service_paise', service,
      'packaging_paise', packaging
    ),
    'round_off_paise', round_off,
    'total_paise', exact + round_off,
    'lines', output_lines
  );
end;
$$;

create or replace function app.insert_composed_line(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_line jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.bill_lines (
    restaurant_id,
    bill_id,
    kind,
    menu_item_id,
    variant_id,
    category_id,
    item_name,
    variant_name,
    addon_snapshot,
    qty,
    unit_price_paise,
    tax_rate_bp,
    tax_inclusive,
    line_discount_paise,
    tax_paise,
    line_total_paise,
    sort_order
  )
  values (
    p_restaurant_id,
    p_bill_id,
    (p_line->>'kind')::public.bill_line_kind,
    nullif(p_line->>'menu_item_id', '')::uuid,
    nullif(p_line->>'variant_id', '')::uuid,
    nullif(p_line->>'category_id', '')::uuid,
    coalesce(p_line->>'item_name', ''),
    coalesce(p_line->>'variant_name', ''),
    coalesce(p_line->'addon_snapshot', '[]'::jsonb),
    (p_line->>'qty')::integer,
    (p_line->>'unit_price_paise')::bigint,
    (p_line->>'tax_rate_bp')::integer,
    coalesce((p_line->>'tax_inclusive')::boolean, false),
    (p_line->>'line_discount_paise')::bigint,
    (p_line->>'tax_paise')::bigint,
    (p_line->>'line_total_paise')::bigint,
    (p_line->>'sort_order')::integer
  );
end;
$$;

create or replace function app.preview_bill(
  p_lines jsonb,
  p_order_type public.order_type,
  p_discount_ids uuid[]
)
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
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
    p_discount_ids
  ) || jsonb_build_object('order_type', p_order_type);
end;
$$;

create or replace function app.place_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_order_type = 'dine_in' and p_table_id is null then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  if p_table_id is not null and not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if p_customer_id is not null and not exists (
    select 1 from public.customers
    where id = p_customer_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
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
$$;

create or replace function app.add_items(p_bill_id uuid, p_lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  existing jsonb;
  fresh jsonb;
  composed jsonb;
  line jsonb;
  previous text;
  before_state jsonb;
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
    and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Items can be added only while the bill is open' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', item_line.id,
      'menu_item_id', item_line.menu_item_id,
      'variant_id', item_line.variant_id,
      'category_id', item_line.category_id,
      'item_name', item_line.item_name,
      'variant_name', item_line.variant_name,
      'addon_snapshot', item_line.addon_snapshot,
      'qty', item_line.qty,
      'unit_price_paise', item_line.unit_price_paise,
      'addon_unit_paise', (
        select coalesce(sum((addon->>'unit_price_paise')::bigint), 0)
        from jsonb_array_elements(item_line.addon_snapshot) as addon
      ),
      'tax_rate_bp', item_line.tax_rate_bp,
      'tax_inclusive', item_line.tax_inclusive
    )
    order by item_line.sort_order
  ), '[]'::jsonb)
  into existing
  from public.bill_lines as item_line
  where item_line.bill_id = bill.id
    and item_line.kind = 'item';

  fresh := app.snapshot_lines(actor.restaurant_id, bill.order_type, p_lines);
  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    existing || fresh,
    bill.discount_rule_ids
  );
  before_state := jsonb_build_object(
    'status', bill.status,
    'total_paise', bill.total_paise
  );
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  delete from public.bill_lines
  where bill_id = bill.id
    and kind <> 'item';

  for line in select value from jsonb_array_elements(composed->'lines')
  loop
    if line->>'kind' <> 'item' then
      perform app.insert_composed_line(actor.restaurant_id, bill.id, line);
    elsif nullif(line->>'id', '') is not null and line->>'id' <> 'null' then
      update public.bill_lines
      set
        line_discount_paise = (line->>'line_discount_paise')::bigint,
        tax_paise = (line->>'tax_paise')::bigint,
        line_total_paise = (line->>'line_total_paise')::bigint,
        sort_order = (line->>'sort_order')::integer
      where id = (line->>'id')::uuid
        and bill_id = bill.id
        and kind = 'item';
    else
      perform app.insert_composed_line(actor.restaurant_id, bill.id, line);
    end if;
  end loop;

  update public.bills
  set
    subtotal_paise = (composed->>'subtotal_paise')::bigint,
    discount_paise = (composed->>'discount_paise')::bigint,
    tax_breakup = composed->'tax_breakup',
    round_off_paise = (composed->>'round_off_paise')::bigint,
    total_paise = (composed->>'total_paise')::bigint
  where id = bill.id;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'items_added',
    before_state,
    jsonb_build_object(
      'status', 'open',
      'total_paise', (composed->>'total_paise')::bigint
    )
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', 'open',
    'total_paise', (composed->>'total_paise')::bigint
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.settle_bill(p_bill_id uuid, p_payments jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  method text;
  amount bigint;
  paid bigint := 0;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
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
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  if p_payments is null or jsonb_typeof(p_payments) <> 'array' or jsonb_array_length(p_payments) = 0 then
    raise exception 'At least one payment is required' using errcode = '23514';
  end if;

  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    if method not in ('cash', 'card', 'upi', 'wallet', 'loyalty', 'other') then
      raise exception 'Payment method is not recognised' using errcode = '22023';
    end if;
    if coalesce(payment->>'amount_paise', '') !~ '^[1-9][0-9]*$' then
      raise exception 'Payment amount must be a positive number of paise' using errcode = '23514';
    end if;
    amount := (payment->>'amount_paise')::bigint;
    paid := paid + amount;
  end loop;
  if paid <> bill.total_paise then
    raise exception 'Payments must equal the bill total' using errcode = '23514';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    insert into public.payments (
      restaurant_id, bill_id, amount_paise, method, reference, status
    )
    values (
      actor.restaurant_id,
      bill.id,
      (payment->>'amount_paise')::bigint,
      (payment->>'method')::public.payment_method,
      nullif(payment->>'reference', ''),
      'captured'
    );
  end loop;
  update public.bills
  set status = 'settled', settled_by = actor.user_id
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'settled',
    jsonb_build_object('status', 'open', 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'settled', 'total_paise', bill.total_paise, 'paid_paise', paid)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', 'settled',
    'total_paise', bill.total_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.change_bill_status(
  p_bill_id uuid,
  p_reason text,
  p_to public.bill_status,
  p_action text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
  reason text := btrim(coalesce(p_reason, ''));
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if p_to = 'void' and bill.status not in ('open', 'settled') then
    raise exception 'This bill cannot be voided' using errcode = '42501';
  end if;
  if p_to = 'returned' and bill.status <> 'settled' then
    raise exception 'Only a settled bill can be returned' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set status = p_to
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    p_action,
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', p_to, 'total_paise', bill.total_paise),
    reason
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', p_to,
    'total_paise', bill.total_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.void_bill(p_bill_id uuid, p_reason text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.change_bill_status(p_bill_id, p_reason, 'void', 'voided');
$$;

create or replace function app.return_bill(p_bill_id uuid, p_reason text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.change_bill_status(p_bill_id, p_reason, 'returned', 'returned');
$$;

revoke all on function app.round_div(bigint, bigint) from public, anon, authenticated;
revoke all on function app.financial_year(timestamptz, text) from public;
revoke all on function app.billing_actor(variadic public.staff_role[]) from public;
revoke all on function app.menu_price_paise(uuid, public.order_type, uuid, uuid, bigint) from public;
revoke all on function app.with_bill_write(text) from public;
revoke all on function app.restore_bill_write(text) from public;
revoke all on function app.allocate_bill_no(uuid, uuid, timestamptz) from public;
revoke all on function app.snapshot_lines(uuid, public.order_type, jsonb) from public;
revoke all on function app.compose_bill(uuid, public.staff_role, jsonb, uuid[]) from public;
revoke all on function app.insert_composed_line(uuid, uuid, jsonb) from public;
revoke all on function app.change_bill_status(uuid, text, public.bill_status, text) from public;
revoke all on function app.preview_bill(jsonb, public.order_type, uuid[]) from public;
revoke all on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) from public;
revoke all on function app.add_items(uuid, jsonb) from public;
revoke all on function app.settle_bill(uuid, jsonb) from public;
revoke all on function app.void_bill(uuid, text) from public;
revoke all on function app.return_bill(uuid, text) from public;

grant execute on function app.financial_year(timestamptz, text) to authenticated, service_role;
grant execute on function app.preview_bill(jsonb, public.order_type, uuid[]) to authenticated, service_role;
grant execute on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) to authenticated, service_role;
grant execute on function app.add_items(uuid, jsonb) to authenticated, service_role;
grant execute on function app.settle_bill(uuid, jsonb) to authenticated, service_role;
grant execute on function app.void_bill(uuid, text) to authenticated, service_role;
grant execute on function app.return_bill(uuid, text) to authenticated, service_role;
