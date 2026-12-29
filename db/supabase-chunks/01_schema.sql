-- >>> 20261124102520_tenant_foundation.sql
-- Tenant foundation: one restaurant per staff login, deny-by-default RLS.
-- Every policy is the same shape:
--   restaurant_id = app.current_restaurant_id()
--   and app.has_role(<roles that may touch this table>)

create extension if not exists pgcrypto with schema extensions;

do $pg_cron$
begin
  create extension if not exists pg_cron;
exception
  when others then
    raise notice 'pg_cron is not available in this database: %', sqlerrm;
end
$pg_cron$;

create schema app;

revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

create type public.staff_role as enum (
  'owner',
  'manager',
  'cashier',
  'captain',
  'kitchen',
  'inventory'
);

create or replace function app.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

revoke all on function app.touch_updated_at() from public;

create table public.restaurants (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  name text not null default 'Unnamed restaurant',
  legal_name text,
  address text,
  gstin text,
  state_code text,
  fssai_no text,
  timezone text not null default 'Asia/Kolkata',
  currency text not null default 'INR',
  invoice_prefix text not null default 'INV',
  logo_path text,
  brand jsonb not null default '{}'::jsonb,
  tax_defaults jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint restaurants_restaurant_id_fkey
    foreign key (restaurant_id) references public.restaurants (id),
  constraint restaurants_currency_chk check (currency = 'INR')
);

create index restaurants_restaurant_id_idx on public.restaurants (restaurant_id);

create table public.feature_flags (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  key text not null,
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint feature_flags_restaurant_key_unique unique (restaurant_id, key)
);

create index feature_flags_restaurant_id_idx on public.feature_flags (restaurant_id);

create table public.staff (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  user_id uuid not null references auth.users (id),
  role public.staff_role not null,
  pin_hash text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint staff_user_id_unique unique (user_id)
);

create index staff_restaurant_id_idx on public.staff (restaurant_id);

create table public.terminals (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Terminal',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index terminals_restaurant_id_idx on public.terminals (restaurant_id);

create table public.floors (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Floor',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint floors_id_restaurant_unique unique (id, restaurant_id)
);

create index floors_restaurant_id_idx on public.floors (restaurant_id);

create table public.dining_tables (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  floor_id uuid,
  name text not null default 'Table',
  qr_token text not null default encode(extensions.gen_random_bytes(16), 'hex'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint dining_tables_qr_token_unique unique (qr_token),
  constraint dining_tables_floor_same_restaurant_fkey
    foreign key (floor_id, restaurant_id)
    references public.floors (id, restaurant_id)
);

create index dining_tables_restaurant_id_idx on public.dining_tables (restaurant_id);

-- Kitchen may not read this table. Amounts are integer paise.
create table public.payments (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  amount_paise bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payments_amount_paise_chk check (amount_paise >= 0)
);

create index payments_restaurant_id_idx on public.payments (restaurant_id);

create trigger restaurants_touch_updated_at
before update on public.restaurants
for each row execute function app.touch_updated_at();

create trigger feature_flags_touch_updated_at
before update on public.feature_flags
for each row execute function app.touch_updated_at();

create trigger staff_touch_updated_at
before update on public.staff
for each row execute function app.touch_updated_at();

create trigger terminals_touch_updated_at
before update on public.terminals
for each row execute function app.touch_updated_at();

create trigger floors_touch_updated_at
before update on public.floors
for each row execute function app.touch_updated_at();

create trigger dining_tables_touch_updated_at
before update on public.dining_tables
for each row execute function app.touch_updated_at();

create trigger payments_touch_updated_at
before update on public.payments
for each row execute function app.touch_updated_at();

-- Reads the caller's active staff row. Security definer so policies can
-- resolve the tenant without recursing through staff RLS.
create or replace function app.current_restaurant_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.restaurant_id
  from public.staff as s
  where s.user_id = (select auth.uid())
    and s.active
  limit 1
$$;

create or replace function app.has_role(variadic requested public.staff_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.staff as s
    where s.user_id = (select auth.uid())
      and s.active
      and s.role = any (requested)
  )
$$;

revoke all on function app.current_restaurant_id() from public;
revoke all on function app.has_role(variadic public.staff_role[]) from public;
grant execute on function app.current_restaurant_id() to authenticated, service_role;
grant execute on function app.has_role(variadic public.staff_role[]) to authenticated, service_role;

alter table public.restaurants enable row level security;
alter table public.feature_flags enable row level security;
alter table public.staff enable row level security;
alter table public.terminals enable row level security;
alter table public.floors enable row level security;
alter table public.dining_tables enable row level security;
alter table public.payments enable row level security;

alter table public.restaurants force row level security;
alter table public.feature_flags force row level security;
alter table public.staff force row level security;
alter table public.terminals force row level security;
alter table public.floors force row level security;
alter table public.dining_tables force row level security;
alter table public.payments force row level security;

grant select, insert, update, delete on table
  public.restaurants,
  public.feature_flags,
  public.staff,
  public.terminals,
  public.floors,
  public.dining_tables,
  public.payments
to authenticated, service_role;

revoke all on table
  public.restaurants,
  public.feature_flags,
  public.staff,
  public.terminals,
  public.floors,
  public.dining_tables,
  public.payments
from anon, public;

-- Staff of this restaurant. Kitchen is included.
create policy tenant_isolation on public.restaurants
for all to authenticated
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
)
with check (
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

create policy tenant_isolation on public.feature_flags
for all to authenticated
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
)
with check (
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

create policy tenant_isolation on public.staff
for all to authenticated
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
)
with check (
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

create policy tenant_isolation on public.terminals
for all to authenticated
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
)
with check (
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

create policy tenant_isolation on public.floors
for all to authenticated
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
)
with check (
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

create policy tenant_isolation on public.dining_tables
for all to authenticated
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
)
with check (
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

-- Same predicate, without kitchen.
create policy tenant_isolation on public.payments
for all to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'inventory'::public.staff_role
  ))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

-- >>> 20261124105254_staff_pin_and_owner_writes.sql
-- Owner is the only role that can write staff rows.
-- Cashier PIN checks stay in app so the hash is never selected by the client.

drop policy tenant_isolation on public.staff;

create policy tenant_isolation on public.staff
for select
to authenticated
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

create policy tenant_isolation_owner on public.staff
for all
to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

create table app.pin_attempts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  caller_user_id uuid not null,
  succeeded boolean not null,
  created_at timestamptz not null default now()
);

create index pin_attempts_restaurant_id_caller_idx
  on app.pin_attempts (restaurant_id, caller_user_id, created_at);

alter table app.pin_attempts enable row level security;
alter table app.pin_attempts force row level security;

revoke all on table app.pin_attempts from public, anon, authenticated, service_role;

create or replace function app.match_cashier_pin(pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid;
  restaurant uuid;
  failures integer;
  matched uuid;
begin
  caller := (select auth.uid());
  restaurant := (select app.current_restaurant_id());

  if caller is null or restaurant is null then
    return jsonb_build_object('status', 'denied');
  end if;

  select count(*)
  into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = restaurant
    and attempt.caller_user_id = caller
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';

  if failures >= 5 then
    return jsonb_build_object('status', 'limited');
  end if;

  if pin is null or pin !~ '^[0-9]{4,6}$' then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, caller, false);
    return jsonb_build_object('status', 'denied');
  end if;

  select s.user_id
  into matched
  from public.staff as s
  where s.restaurant_id = restaurant
    and s.role = 'cashier'
    and s.active
    and s.pin_hash is not null
    and s.pin_hash = extensions.crypt(pin, s.pin_hash)
  limit 1;

  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (restaurant, caller, matched is not null);

  if matched is null then
    return jsonb_build_object('status', 'denied');
  end if;

  return jsonb_build_object('status', 'ok', 'user_id', matched);
end;
$$;

create or replace function app.set_staff_pin(target_user uuid, pin text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can set a pin';
  end if;

  if pin is null or pin !~ '^[0-9]{4,6}$' then
    raise exception 'pin must be 4 to 6 digits';
  end if;

  update public.staff
  set pin_hash = extensions.crypt(pin, extensions.gen_salt('bf'))
  where user_id = target_user
    and restaurant_id = (select app.current_restaurant_id())
    and role = 'cashier';

  if not found then
    raise exception 'cashier not found';
  end if;
end;
$$;

revoke all on function app.match_cashier_pin(text) from public;
revoke all on function app.set_staff_pin(uuid, text) from public;
grant execute on function app.match_cashier_pin(text) to authenticated;
grant execute on function app.set_staff_pin(uuid, text) to authenticated;

-- >>> 20261124113619_menu_management.sql
-- Menu: stations are required, prices are integer paise, and quotes are SQL.

create type public.diet_kind as enum ('veg', 'non_veg', 'egg');
create type public.order_type as enum ('dine_in', 'takeaway', 'delivery', 'aggregator');
create type public.discount_kind as enum ('percent', 'flat');
create type public.discount_scope as enum ('item', 'category', 'bill');

create table public.stations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Station',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stations_name_unique unique (restaurant_id, name)
);

create index stations_restaurant_id_idx on public.stations (restaurant_id);

create table public.menu_categories (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Category',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint menu_categories_name_unique unique (restaurant_id, name)
);

create index menu_categories_restaurant_id_idx on public.menu_categories (restaurant_id);

create table public.menu_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  category_id uuid references public.menu_categories (id),
  station_id uuid not null references public.stations (id),
  name text not null default 'Item',
  diet public.diet_kind not null default 'veg',
  hsn_code text,
  tax_rate_bp integer not null default 0,
  tax_inclusive boolean not null default false,
  image_path text,
  active boolean not null default true,
  available boolean not null default true,
  sku text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint menu_items_tax_rate_chk check (tax_rate_bp between 0 and 10000),
  constraint menu_items_sku_unique unique (restaurant_id, sku)
);

create index menu_items_restaurant_id_idx on public.menu_items (restaurant_id);

create table public.menu_item_variants (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.menu_items (id),
  name text not null default 'Regular',
  price_paise bigint not null default 0,
  sku text,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint menu_item_variants_price_chk check (price_paise >= 0)
);

create index menu_item_variants_restaurant_id_idx
  on public.menu_item_variants (restaurant_id);

create table public.addon_groups (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.menu_items (id),
  name text not null default 'Add-ons',
  min_select integer not null default 0,
  max_select integer not null default 1,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint addon_groups_select_chk check (
    min_select >= 0 and max_select >= min_select
  )
);

create index addon_groups_restaurant_id_idx on public.addon_groups (restaurant_id);

create table public.addons (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  group_id uuid not null references public.addon_groups (id),
  name text not null default 'Add-on',
  price_paise bigint not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint addons_price_chk check (price_paise >= 0)
);

create index addons_restaurant_id_idx on public.addons (restaurant_id);

create table public.price_lists (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  order_type public.order_type not null,
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint price_lists_order_type_unique unique (restaurant_id, order_type)
);

create index price_lists_restaurant_id_idx on public.price_lists (restaurant_id);

create table public.price_list_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  price_list_id uuid not null references public.price_lists (id),
  variant_id uuid references public.menu_item_variants (id),
  addon_id uuid references public.addons (id),
  price_paise bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint price_list_items_price_chk check (price_paise >= 0),
  constraint price_list_items_target_chk check (
    (variant_id is not null and addon_id is null)
    or (variant_id is null and addon_id is not null)
  ),
  constraint price_list_items_variant_unique unique (price_list_id, variant_id),
  constraint price_list_items_addon_unique unique (price_list_id, addon_id)
);

create index price_list_items_restaurant_id_idx
  on public.price_list_items (restaurant_id);

create table public.discount_rules (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null default 'Discount',
  kind public.discount_kind not null default 'percent',
  percent_bp integer default 0,
  flat_paise bigint,
  scope public.discount_scope not null default 'bill',
  menu_item_id uuid references public.menu_items (id),
  category_id uuid references public.menu_categories (id),
  valid_from timestamptz,
  valid_until timestamptz,
  start_minute smallint,
  end_minute smallint,
  requires_manager_approval boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint discount_rules_percent_chk check (
    percent_bp is null or percent_bp between 0 and 10000
  ),
  constraint discount_rules_flat_chk check (
    flat_paise is null or flat_paise >= 0
  ),
  constraint discount_rules_kind_chk check (
    (kind = 'percent' and percent_bp is not null)
    or (kind = 'flat' and flat_paise is not null)
  ),
  constraint discount_rules_scope_chk check (
    (scope = 'item' and menu_item_id is not null and category_id is null)
    or (scope = 'category' and category_id is not null and menu_item_id is null)
    or (scope = 'bill' and menu_item_id is null and category_id is null)
  ),
  constraint discount_rules_minute_chk check (
    (start_minute is null and end_minute is null)
    or (
      start_minute between 0 and 1439
      and end_minute between 0 and 1439
    )
  )
);

create index discount_rules_restaurant_id_idx on public.discount_rules (restaurant_id);

create table public.discount_role_caps (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  rule_id uuid not null references public.discount_rules (id),
  role public.staff_role not null,
  max_paise bigint not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint discount_role_caps_max_chk check (max_paise >= 0),
  constraint discount_role_caps_role_unique unique (rule_id, role)
);

create index discount_role_caps_restaurant_id_idx
  on public.discount_role_caps (restaurant_id);

create trigger stations_touch
  before update on public.stations
  for each row execute function app.touch_updated_at();
create trigger menu_categories_touch
  before update on public.menu_categories
  for each row execute function app.touch_updated_at();
create trigger menu_items_touch
  before update on public.menu_items
  for each row execute function app.touch_updated_at();
create trigger menu_item_variants_touch
  before update on public.menu_item_variants
  for each row execute function app.touch_updated_at();
create trigger addon_groups_touch
  before update on public.addon_groups
  for each row execute function app.touch_updated_at();
create trigger addons_touch
  before update on public.addons
  for each row execute function app.touch_updated_at();
create trigger price_lists_touch
  before update on public.price_lists
  for each row execute function app.touch_updated_at();
create trigger price_list_items_touch
  before update on public.price_list_items
  for each row execute function app.touch_updated_at();
create trigger discount_rules_touch
  before update on public.discount_rules
  for each row execute function app.touch_updated_at();
create trigger discount_role_caps_touch
  before update on public.discount_role_caps
  for each row execute function app.touch_updated_at();

alter table public.stations enable row level security;
alter table public.menu_categories enable row level security;
alter table public.menu_items enable row level security;
alter table public.menu_item_variants enable row level security;
alter table public.addon_groups enable row level security;
alter table public.addons enable row level security;
alter table public.price_lists enable row level security;
alter table public.price_list_items enable row level security;
alter table public.discount_rules enable row level security;
alter table public.discount_role_caps enable row level security;

alter table public.stations force row level security;
alter table public.menu_categories force row level security;
alter table public.menu_items force row level security;
alter table public.menu_item_variants force row level security;
alter table public.addon_groups force row level security;
alter table public.addons force row level security;
alter table public.price_lists force row level security;
alter table public.price_list_items force row level security;
alter table public.discount_rules force row level security;
alter table public.discount_role_caps force row level security;

grant select, insert, update, delete on table
  public.stations,
  public.menu_categories,
  public.menu_items,
  public.menu_item_variants,
  public.addon_groups,
  public.addons,
  public.price_lists,
  public.price_list_items,
  public.discount_rules,
  public.discount_role_caps
to authenticated, service_role;

revoke all on table
  public.stations,
  public.menu_categories,
  public.menu_items,
  public.menu_item_variants,
  public.addon_groups,
  public.addons,
  public.price_lists,
  public.price_list_items,
  public.discount_rules,
  public.discount_role_caps
from anon, public;

-- Read for every staff role. Writes for owner and manager only.
do $policies$
declare
  tbl text;
begin
  foreach tbl in array array[
    'stations',
    'menu_categories',
    'menu_items',
    'menu_item_variants',
    'addon_groups',
    'addons',
    'price_lists',
    'price_list_items',
    'discount_rules',
    'discount_role_caps'
  ]
  loop
    execute format(
      $sql$
        create policy tenant_isolation on public.%I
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
        )
      $sql$,
      tbl
    );
    execute format(
      $sql$
        create policy tenant_isolation_editors on public.%I
        for all to authenticated
        using (
          restaurant_id = (select app.current_restaurant_id())
          and (select app.has_role(
            'owner'::public.staff_role,
            'manager'::public.staff_role
          ))
        )
        with check (
          restaurant_id = (select app.current_restaurant_id())
          and (select app.has_role(
            'owner'::public.staff_role,
            'manager'::public.staff_role
          ))
        )
      $sql$,
      tbl
    );
  end loop;
end
$policies$;

create or replace function app.assert_menu_editor()
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  restaurant uuid;
begin
  restaurant := app.current_restaurant_id();
  if restaurant is null
    or not app.has_role(
      'owner'::public.staff_role,
      'manager'::public.staff_role
    )
  then
    raise exception 'Menu changes require an owner or manager'
      using errcode = '42501';
  end if;
  return restaurant;
end;
$$;