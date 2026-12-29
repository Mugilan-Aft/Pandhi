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

create or replace function app.save_station(p_id uuid, p_name text)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_name is null or btrim(p_name) = '' then
    raise exception 'Station name is required' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.stations (restaurant_id, name)
    values (restaurant, btrim(p_name))
    returning id into saved;
  else
    update public.stations
    set name = btrim(p_name)
    where id = p_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Station was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.save_menu_category(p_id uuid, p_name text)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_name is null or btrim(p_name) = '' then
    raise exception 'Category name is required' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.menu_categories (restaurant_id, name)
    values (restaurant, btrim(p_name))
    returning id into saved;
  else
    update public.menu_categories
    set name = btrim(p_name)
    where id = p_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Category was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.save_menu_item(
  p_id uuid,
  p_name text,
  p_category_id uuid,
  p_station_id uuid,
  p_diet public.diet_kind,
  p_hsn_code text,
  p_tax_rate_bp integer,
  p_tax_inclusive boolean,
  p_image_path text,
  p_active boolean,
  p_available boolean,
  p_sku text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_station_id is null then
    raise exception 'A station is required' using errcode = '23502';
  end if;
  if p_name is null or btrim(p_name) = '' then
    raise exception 'Item name is required' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.menu_items (
      restaurant_id,
      category_id,
      station_id,
      name,
      diet,
      hsn_code,
      tax_rate_bp,
      tax_inclusive,
      image_path,
      active,
      available,
      sku
    )
    values (
      restaurant,
      p_category_id,
      p_station_id,
      btrim(p_name),
      coalesce(p_diet, 'veg'::public.diet_kind),
      nullif(btrim(p_hsn_code), ''),
      coalesce(p_tax_rate_bp, 0),
      coalesce(p_tax_inclusive, false),
      nullif(btrim(p_image_path), ''),
      coalesce(p_active, true),
      coalesce(p_available, true),
      nullif(btrim(p_sku), '')
    )
    returning id into saved;
  else
    update public.menu_items
    set
      category_id = p_category_id,
      station_id = p_station_id,
      name = btrim(p_name),
      diet = coalesce(p_diet, diet),
      hsn_code = nullif(btrim(p_hsn_code), ''),
      tax_rate_bp = coalesce(p_tax_rate_bp, tax_rate_bp),
      tax_inclusive = coalesce(p_tax_inclusive, tax_inclusive),
      image_path = nullif(btrim(p_image_path), ''),
      active = coalesce(p_active, active),
      available = coalesce(p_available, available),
      sku = nullif(btrim(p_sku), '')
    where id = p_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Item was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.save_variant(
  p_id uuid,
  p_item_id uuid,
  p_name text,
  p_price_paise bigint,
  p_sku text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_item_id is null then
    raise exception 'Variant needs an item' using errcode = '23502';
  end if;
  if p_price_paise is null or p_price_paise < 0 then
    raise exception 'Variant price must be zero or more' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise, sku
    )
    values (
      restaurant,
      p_item_id,
      coalesce(nullif(btrim(p_name), ''), 'Regular'),
      p_price_paise,
      nullif(btrim(p_sku), '')
    )
    returning id into saved;
  else
    update public.menu_item_variants
    set
      name = coalesce(nullif(btrim(p_name), ''), name),
      price_paise = p_price_paise,
      sku = nullif(btrim(p_sku), '')
    where id = p_id
      and item_id = p_item_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Variant was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.save_addon_group(
  p_id uuid,
  p_item_id uuid,
  p_name text,
  p_min_select integer,
  p_max_select integer
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_item_id is null then
    raise exception 'Add-on group needs an item' using errcode = '23502';
  end if;
  if p_min_select is null or p_max_select is null or p_min_select < 0 or p_max_select < p_min_select then
    raise exception 'Add-on selection limits are invalid' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.addon_groups (
      restaurant_id, item_id, name, min_select, max_select
    )
    values (
      restaurant,
      p_item_id,
      coalesce(nullif(btrim(p_name), ''), 'Add-ons'),
      p_min_select,
      p_max_select
    )
    returning id into saved;
  else
    update public.addon_groups
    set
      name = coalesce(nullif(btrim(p_name), ''), name),
      min_select = p_min_select,
      max_select = p_max_select
    where id = p_id
      and item_id = p_item_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Add-on group was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.save_addon(
  p_id uuid,
  p_group_id uuid,
  p_name text,
  p_price_paise bigint
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
begin
  if p_group_id is null then
    raise exception 'Add-on needs a group' using errcode = '23502';
  end if;
  if p_price_paise is null or p_price_paise < 0 then
    raise exception 'Add-on price must be zero or more' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.addons (restaurant_id, group_id, name, price_paise)
    values (
      restaurant,
      p_group_id,
      coalesce(nullif(btrim(p_name), ''), 'Add-on'),
      p_price_paise
    )
    returning id into saved;
  else
    update public.addons
    set
      name = coalesce(nullif(btrim(p_name), ''), name),
      price_paise = p_price_paise
    where id = p_id
      and group_id = p_group_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;
  if saved is null then
    raise exception 'Add-on was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

create or replace function app.ensure_price_lists()
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  kind public.order_type;
begin
  foreach kind in array array[
    'dine_in'::public.order_type,
    'takeaway'::public.order_type,
    'delivery'::public.order_type,
    'aggregator'::public.order_type
  ]
  loop
    insert into public.price_lists (restaurant_id, order_type, name)
    values (restaurant, kind, kind::text)
    on conflict (restaurant_id, order_type) do nothing;
  end loop;
end;
$$;

create or replace function app.set_order_price(
  p_order_type public.order_type,
  p_variant_id uuid,
  p_addon_id uuid,
  p_price_paise bigint
)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  list_id uuid;
begin
  if (p_variant_id is null) = (p_addon_id is null) then
    raise exception 'Set a price on a variant or an add-on' using errcode = '23514';
  end if;
  perform app.ensure_price_lists();
  select id into list_id
  from public.price_lists
  where restaurant_id = restaurant
    and order_type = p_order_type;
  if p_price_paise is null then
    delete from public.price_list_items
    where price_list_id = list_id
      and variant_id is not distinct from p_variant_id
      and addon_id is not distinct from p_addon_id;
    return;
  end if;
  if p_price_paise < 0 then
    raise exception 'Price must be zero or more' using errcode = '23514';
  end if;
  if p_variant_id is not null then
    insert into public.price_list_items (
      restaurant_id, price_list_id, variant_id, price_paise
    )
    values (restaurant, list_id, p_variant_id, p_price_paise)
    on conflict (price_list_id, variant_id) do update
    set price_paise = excluded.price_paise;
  else
    insert into public.price_list_items (
      restaurant_id, price_list_id, addon_id, price_paise
    )
    values (restaurant, list_id, p_addon_id, p_price_paise)
    on conflict (price_list_id, addon_id) do update
    set price_paise = excluded.price_paise;
  end if;
end;
$$;

create or replace function app.resolved_price_paise(
  p_order_type public.order_type,
  p_variant_id uuid,
  p_addon_id uuid,
  p_base_paise bigint
)
returns bigint
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (
      select pli.price_paise
      from public.price_list_items as pli
      join public.price_lists as pl on pl.id = pli.price_list_id
      where pl.restaurant_id = app.current_restaurant_id()
        and pl.order_type = p_order_type
        and pl.active
        and pli.variant_id is not distinct from p_variant_id
        and pli.addon_id is not distinct from p_addon_id
      limit 1
    ),
    p_base_paise
  );
$$;

create or replace function app.quote_menu_line(
  p_variant_id uuid,
  p_addon_ids uuid[],
  p_order_type public.order_type
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  base_paise bigint;
  variant_paise bigint;
  addon_paise bigint;
begin
  if app.current_restaurant_id() is null then
    raise exception 'Sign in is required' using errcode = '42501';
  end if;
  select price_paise into base_paise
  from public.menu_item_variants
  where id = p_variant_id;
  if base_paise is null then
    raise exception 'Variant was not found' using errcode = 'P0002';
  end if;
  variant_paise := app.resolved_price_paise(
    p_order_type, p_variant_id, null, base_paise
  );
  select coalesce(sum(
    app.resolved_price_paise(p_order_type, null, addon.id, addon.price_paise)
  ), 0)
  into addon_paise
  from public.addons as addon
  where addon.id = any(coalesce(p_addon_ids, '{}'::uuid[]));
  return jsonb_build_object(
    'order_type', p_order_type,
    'variant_price_paise', variant_paise,
    'addon_total_paise', addon_paise,
    'total_paise', variant_paise + addon_paise
  );
end;
$$;

create or replace function app.save_discount_rule(
  p_id uuid,
  p_name text,
  p_kind public.discount_kind,
  p_percent_bp integer,
  p_flat_paise bigint,
  p_scope public.discount_scope,
  p_menu_item_id uuid,
  p_category_id uuid,
  p_valid_from timestamptz,
  p_valid_until timestamptz,
  p_start_minute smallint,
  p_end_minute smallint,
  p_requires_manager_approval boolean,
  p_caps jsonb
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved uuid;
  cap jsonb;
begin
  if p_name is null or btrim(p_name) = '' then
    raise exception 'Discount name is required' using errcode = '23514';
  end if;
  if p_id is null then
    insert into public.discount_rules (
      restaurant_id,
      name,
      kind,
      percent_bp,
      flat_paise,
      scope,
      menu_item_id,
      category_id,
      valid_from,
      valid_until,
      start_minute,
      end_minute,
      requires_manager_approval
    )
    values (
      restaurant,
      btrim(p_name),
      p_kind,
      case when p_kind = 'percent' then p_percent_bp else null end,
      case when p_kind = 'flat' then p_flat_paise else null end,
      p_scope,
      case when p_scope = 'item' then p_menu_item_id else null end,
      case when p_scope = 'category' then p_category_id else null end,
      p_valid_from,
      p_valid_until,
      p_start_minute,
      p_end_minute,
      coalesce(p_requires_manager_approval, false)
    )
    returning id into saved;
  else
    update public.discount_rules
    set
      name = btrim(p_name),
      kind = p_kind,
      percent_bp = case when p_kind = 'percent' then p_percent_bp else null end,
      flat_paise = case when p_kind = 'flat' then p_flat_paise else null end,
      scope = p_scope,
      menu_item_id = case when p_scope = 'item' then p_menu_item_id else null end,
      category_id = case when p_scope = 'category' then p_category_id else null end,
      valid_from = p_valid_from,
      valid_until = p_valid_until,
      start_minute = p_start_minute,
      end_minute = p_end_minute,
      requires_manager_approval = coalesce(p_requires_manager_approval, false)
    where id = p_id
      and restaurant_id = restaurant
    returning id into saved;
    delete from public.discount_role_caps
    where rule_id = saved
      and restaurant_id = restaurant;
  end if;
  if saved is null then
    raise exception 'Discount was not saved' using errcode = '42501';
  end if;
  for cap in
    select value from jsonb_array_elements(coalesce(p_caps, '[]'::jsonb))
  loop
    insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
    values (
      restaurant,
      saved,
      (cap->>'role')::public.staff_role,
      (cap->>'max_paise')::bigint
    );
  end loop;
  return saved;
end;
$$;

create or replace function app.discount_paise(
  p_rule_id uuid,
  p_subtotal_paise bigint,
  p_role public.staff_role
)
returns bigint
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  rule public.discount_rules%rowtype;
  raw_paise bigint;
  cap_paise bigint;
  minute_now integer;
  zone text;
begin
  if p_subtotal_paise is null or p_subtotal_paise < 0 then
    raise exception 'Subtotal must be zero or more' using errcode = '23514';
  end if;
  select * into rule
  from public.discount_rules
  where id = p_rule_id
    and active;
  if rule.id is null then
    return 0;
  end if;
  if rule.valid_from is not null and pg_catalog.now() < rule.valid_from then
    return 0;
  end if;
  if rule.valid_until is not null and pg_catalog.now() > rule.valid_until then
    return 0;
  end if;
  if rule.start_minute is not null and rule.end_minute is not null then
    select timezone into zone
    from public.restaurants
    where id = rule.restaurant_id;
    minute_now := (
      extract(hour from pg_catalog.now() at time zone zone)::integer * 60
      + extract(minute from pg_catalog.now() at time zone zone)::integer
    );
    if rule.start_minute <= rule.end_minute then
      if minute_now < rule.start_minute or minute_now > rule.end_minute then
        return 0;
      end if;
    elsif minute_now < rule.start_minute and minute_now > rule.end_minute then
      return 0;
    end if;
  end if;
  if rule.kind = 'percent' then
    raw_paise := (p_subtotal_paise * rule.percent_bp) / 10000;
  else
    raw_paise := least(rule.flat_paise, p_subtotal_paise);
  end if;
  select max_paise into cap_paise
  from public.discount_role_caps
  where rule_id = rule.id
    and role = p_role;
  if cap_paise is not null then
    raw_paise := least(raw_paise, cap_paise);
  end if;
  return raw_paise;
end;
$$;

create or replace function app.preview_menu_csv(p_rows jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  row_value jsonb;
  index integer := 0;
  errors text[];
  results jsonb := '[]'::jsonb;
  price_text text;
  diet_text text;
begin
  if app.current_restaurant_id() is null
    or not app.has_role(
      'owner'::public.staff_role,
      'manager'::public.staff_role
    )
  then
    raise exception 'Menu changes require an owner or manager'
      using errcode = '42501';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'CSV rows must be a list' using errcode = '22023';
  end if;
  for row_value in select value from jsonb_array_elements(p_rows)
  loop
    errors := '{}'::text[];
    if coalesce(btrim(row_value->>'item_name'), '') = '' then
      errors := errors || 'Item name is required.';
    end if;
    if coalesce(btrim(row_value->>'station'), '') = '' then
      errors := errors || 'A station is required.';
    end if;
    if coalesce(btrim(row_value->>'variant_name'), '') = '' then
      errors := errors || 'Variant name is required.';
    end if;
    price_text := btrim(row_value->>'variant_price_paise');
    if price_text is null or price_text !~ '^[0-9]+$' then
      errors := errors || 'Variant price must be a whole number of paise.';
    end if;
    diet_text := coalesce(nullif(btrim(row_value->>'diet'), ''), 'veg');
    if diet_text not in ('veg', 'non_veg', 'egg') then
      errors := errors || 'Diet must be veg, non_veg, or egg.';
    end if;
    price_text := coalesce(nullif(btrim(row_value->>'tax_rate_bp'), ''), '0');
    if price_text !~ '^[0-9]+$' or price_text::integer > 10000 then
      errors := errors || 'Tax rate must be between 0 and 10000 basis points.';
    end if;
    if coalesce(btrim(row_value->>'addon_name'), '') <> '' then
      if coalesce(btrim(row_value->>'addon_price_paise'), '') !~ '^[0-9]+$' then
        errors := errors || 'Add-on price must be a whole number of paise.';
      end if;
    end if;
    results := results || jsonb_build_array(
      jsonb_build_object('index', index, 'errors', to_jsonb(errors))
    );
    index := index + 1;
  end loop;
  return jsonb_build_object(
    'rows', results,
    'valid', not exists (
      select 1
      from jsonb_array_elements(results) as result
      where jsonb_array_length(result->'errors') > 0
    )
  );
end;
$$;

create or replace function app.import_menu_csv(p_rows jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  preview jsonb;
  row_value jsonb;
  restaurant uuid;
  station_id uuid;
  category_id uuid;
  item_id uuid;
  group_id uuid;
begin
  preview := app.preview_menu_csv(p_rows);
  if not (preview->>'valid')::boolean then
    return preview;
  end if;
  restaurant := app.assert_menu_editor();
  for row_value in select value from jsonb_array_elements(p_rows)
  loop
    insert into public.stations (restaurant_id, name)
    values (restaurant, btrim(row_value->>'station'))
    on conflict (restaurant_id, name) do update
    set name = excluded.name
    returning id into station_id;
    category_id := null;
    if coalesce(btrim(row_value->>'category'), '') <> '' then
      insert into public.menu_categories (restaurant_id, name)
      values (restaurant, btrim(row_value->>'category'))
      on conflict (restaurant_id, name) do update
      set name = excluded.name
      returning id into category_id;
    end if;
    insert into public.menu_items (
      restaurant_id,
      category_id,
      station_id,
      name,
      diet,
      hsn_code,
      tax_rate_bp,
      tax_inclusive,
      active,
      available,
      sku
    )
    values (
      restaurant,
      category_id,
      station_id,
      btrim(row_value->>'item_name'),
      coalesce(nullif(btrim(row_value->>'diet'), ''), 'veg')::public.diet_kind,
      nullif(btrim(row_value->>'hsn_code'), ''),
      coalesce(nullif(btrim(row_value->>'tax_rate_bp'), ''), '0')::integer,
      coalesce(btrim(row_value->>'tax_inclusive'), 'false') in ('true', 't', '1', 'yes'),
      coalesce(btrim(row_value->>'active'), 'true') in ('true', 't', '1', 'yes'),
      coalesce(btrim(row_value->>'available'), 'true') in ('true', 't', '1', 'yes'),
      nullif(btrim(row_value->>'sku'), '')
    )
    returning id into item_id;
    perform app.save_variant(
      null,
      item_id,
      btrim(row_value->>'variant_name'),
      (btrim(row_value->>'variant_price_paise'))::bigint,
      null
    );
    if coalesce(btrim(row_value->>'addon_name'), '') <> '' then
      group_id := app.save_addon_group(
        null,
        item_id,
        coalesce(nullif(btrim(row_value->>'addon_group'), ''), 'Add-ons'),
        coalesce(nullif(btrim(row_value->>'addon_min'), ''), '0')::integer,
        coalesce(nullif(btrim(row_value->>'addon_max'), ''), '1')::integer
      );
      perform app.save_addon(
        null,
        group_id,
        btrim(row_value->>'addon_name'),
        (btrim(row_value->>'addon_price_paise'))::bigint
      );
    end if;
  end loop;
  return preview || jsonb_build_object('imported', jsonb_array_length(p_rows));
end;
$$;

create or replace function app.export_menu_csv()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    'item_name,category,station,diet,hsn_code,tax_rate_bp,tax_inclusive,sku,variant_name,variant_price_paise,addon_group,addon_name,addon_price_paise,addon_min,addon_max,active,available'
    || pg_catalog.chr(10)
    || string_agg(
      concat_ws(
        ',',
        item.name,
        coalesce(category.name, ''),
        station.name,
        item.diet::text,
        coalesce(item.hsn_code, ''),
        item.tax_rate_bp::text,
        item.tax_inclusive::text,
        coalesce(item.sku, ''),
        variant.name,
        variant.price_paise::text,
        coalesce(addon_group.name, ''),
        coalesce(addon.name, ''),
        coalesce(addon.price_paise::text, ''),
        coalesce(addon_group.min_select::text, ''),
        coalesce(addon_group.max_select::text, ''),
        item.active::text,
        item.available::text
      ),
      pg_catalog.chr(10)
      order by item.name, variant.name, addon.name
    ),
    ''
  )
  from public.menu_items as item
  join public.stations as station on station.id = item.station_id
  join public.menu_item_variants as variant on variant.item_id = item.id
  left join public.menu_categories as category on category.id = item.category_id
  left join public.addon_groups as addon_group on addon_group.item_id = item.id
  left join public.addons as addon on addon.group_id = addon_group.id
  where item.restaurant_id = app.current_restaurant_id();
$$;

revoke all on function app.assert_menu_editor() from public;
revoke all on function app.save_station(uuid, text) from public;
revoke all on function app.save_menu_category(uuid, text) from public;
revoke all on function app.save_menu_item(uuid, text, uuid, uuid, public.diet_kind, text, integer, boolean, text, boolean, boolean, text) from public;
revoke all on function app.save_variant(uuid, uuid, text, bigint, text) from public;
revoke all on function app.save_addon_group(uuid, uuid, text, integer, integer) from public;
revoke all on function app.save_addon(uuid, uuid, text, bigint) from public;
revoke all on function app.ensure_price_lists() from public;
revoke all on function app.set_order_price(public.order_type, uuid, uuid, bigint) from public;
revoke all on function app.resolved_price_paise(public.order_type, uuid, uuid, bigint) from public;
revoke all on function app.quote_menu_line(uuid, uuid[], public.order_type) from public;
revoke all on function app.save_discount_rule(uuid, text, public.discount_kind, integer, bigint, public.discount_scope, uuid, uuid, timestamptz, timestamptz, smallint, smallint, boolean, jsonb) from public;
revoke all on function app.discount_paise(uuid, bigint, public.staff_role) from public;
revoke all on function app.preview_menu_csv(jsonb) from public;
revoke all on function app.import_menu_csv(jsonb) from public;
revoke all on function app.export_menu_csv() from public;

grant execute on function app.assert_menu_editor() to authenticated, service_role;
grant execute on function app.save_station(uuid, text) to authenticated, service_role;
grant execute on function app.save_menu_category(uuid, text) to authenticated, service_role;
grant execute on function app.save_menu_item(uuid, text, uuid, uuid, public.diet_kind, text, integer, boolean, text, boolean, boolean, text) to authenticated, service_role;
grant execute on function app.save_variant(uuid, uuid, text, bigint, text) to authenticated, service_role;
grant execute on function app.save_addon_group(uuid, uuid, text, integer, integer) to authenticated, service_role;
grant execute on function app.save_addon(uuid, uuid, text, bigint) to authenticated, service_role;
grant execute on function app.ensure_price_lists() to authenticated, service_role;
grant execute on function app.set_order_price(public.order_type, uuid, uuid, bigint) to authenticated, service_role;
grant execute on function app.resolved_price_paise(public.order_type, uuid, uuid, bigint) to authenticated, service_role;
grant execute on function app.quote_menu_line(uuid, uuid[], public.order_type) to authenticated, service_role;
grant execute on function app.save_discount_rule(uuid, text, public.discount_kind, integer, bigint, public.discount_scope, uuid, uuid, timestamptz, timestamptz, smallint, smallint, boolean, jsonb) to authenticated, service_role;
grant execute on function app.discount_paise(uuid, bigint, public.staff_role) to authenticated, service_role;
grant execute on function app.preview_menu_csv(jsonb) to authenticated, service_role;
grant execute on function app.import_menu_csv(jsonb) to authenticated, service_role;
grant execute on function app.export_menu_csv() to authenticated, service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'menu',
  'menu',
  true,
  2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy menu_images_read on storage.objects
for select to authenticated
using (
  bucket_id = 'menu'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy menu_images_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'menu'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);

create policy menu_images_update on storage.objects
for update to authenticated
using (
  bucket_id = 'menu'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
)
with check (
  bucket_id = 'menu'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);

create policy menu_images_delete on storage.objects
for delete to authenticated
using (
  bucket_id = 'menu'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);
