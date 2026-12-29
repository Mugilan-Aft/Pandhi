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
