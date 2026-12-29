-- Inventory ledger. On-hand is the sum of stock_movements. Billing functions
-- write the rows; a retry hits the unique key and inserts nothing.

alter table public.restaurants
  add column stock_deduct_on text not null default 'settle',
  add column wastage_approval_paise bigint not null default 50000,
  add constraint restaurants_stock_deduct_chk check (stock_deduct_on in ('settle', 'kot')),
  add constraint restaurants_wastage_approval_chk check (wastage_approval_paise >= 0);

create table public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  item_type text not null default 'raw',
  base_unit text not null,
  purchase_unit text not null default 'unit',
  conversion_factor numeric(18, 6) not null default 1,
  avg_cost_paise bigint not null default 0,
  min_level numeric(18, 6) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint inventory_items_name_chk check (btrim(name) <> ''),
  constraint inventory_items_type_chk check (
    item_type in ('raw', 'semi_finished', 'finished', 'packaged')
  ),
  constraint inventory_items_units_chk check (
    btrim(base_unit) <> '' and btrim(purchase_unit) <> ''
  ),
  constraint inventory_items_conversion_chk check (conversion_factor > 0),
  constraint inventory_items_cost_chk check (avg_cost_paise >= 0),
  constraint inventory_items_min_chk check (min_level >= 0)
);

create index inventory_items_restaurant_id_idx on public.inventory_items (restaurant_id);

create trigger inventory_items_touch_updated_at
before update on public.inventory_items
for each row execute function app.touch_updated_at();

create table public.recipes (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  menu_item_id uuid references public.menu_items (id) on delete cascade,
  variant_id uuid references public.menu_item_variants (id) on delete cascade,
  addon_id uuid references public.addons (id) on delete cascade,
  inventory_item_id uuid references public.inventory_items (id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipes_one_target_chk check (
    pg_catalog.num_nonnulls(menu_item_id, variant_id, addon_id, inventory_item_id) = 1
  )
);

create index recipes_restaurant_id_idx on public.recipes (restaurant_id);
create unique index recipes_variant_uidx
  on public.recipes (restaurant_id, variant_id)
  where variant_id is not null;
create unique index recipes_item_uidx
  on public.recipes (restaurant_id, menu_item_id)
  where menu_item_id is not null;
create unique index recipes_addon_uidx
  on public.recipes (restaurant_id, addon_id)
  where addon_id is not null;
create unique index recipes_production_uidx
  on public.recipes (restaurant_id, inventory_item_id)
  where inventory_item_id is not null;

create trigger recipes_touch_updated_at
before update on public.recipes
for each row execute function app.touch_updated_at();

create table public.recipe_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  recipe_id uuid not null references public.recipes (id) on delete cascade,
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  wastage_bp integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipe_lines_qty_chk check (qty_base > 0),
  constraint recipe_lines_wastage_chk check (wastage_bp >= 0 and wastage_bp < 10000),
  unique (recipe_id, item_id)
);

create index recipe_lines_restaurant_id_idx on public.recipe_lines (restaurant_id);
create index recipe_lines_item_id_idx on public.recipe_lines (item_id);

create trigger recipe_lines_touch_updated_at
before update on public.recipe_lines
for each row execute function app.touch_updated_at();

create table public.recipe_outputs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  recipe_id uuid not null references public.recipes (id) on delete cascade,
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipe_outputs_qty_chk check (qty_base > 0),
  unique (recipe_id, item_id)
);

create index recipe_outputs_restaurant_id_idx on public.recipe_outputs (restaurant_id);

create trigger recipe_outputs_touch_updated_at
before update on public.recipe_outputs
for each row execute function app.touch_updated_at();

create table public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  movement_type text not null,
  qty numeric(18, 6) not null,
  bill_line_id uuid references public.bill_lines (id),
  reason text,
  created_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  constraint stock_movements_type_chk check (
    movement_type in (
      'sale', 'void', 'return', 'purchase', 'adjustment', 'count',
      'wastage', 'production_consume', 'production_output', 'byproduct'
    )
  ),
  constraint stock_movements_qty_chk check (qty <> 0),
  constraint stock_movements_line_item_type_key unique (bill_line_id, item_id, movement_type)
);

create index stock_movements_restaurant_id_idx on public.stock_movements (restaurant_id);
create index stock_movements_item_id_idx on public.stock_movements (item_id);
create index stock_movements_bill_line_id_idx on public.stock_movements (bill_line_id);

comment on table public.stock_movements is
  'Append-only stock ledger. On-hand is the sum of qty.';

create table public.stock_counts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  system_qty numeric(18, 6) not null,
  counted_qty numeric(18, 6) not null,
  variance_qty numeric(18, 6) not null,
  note text,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now()
);

create index stock_counts_restaurant_id_idx on public.stock_counts (restaurant_id);

create table public.stock_wastage (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  reason text not null,
  note text,
  photo_path text,
  cost_paise bigint not null,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  constraint stock_wastage_qty_chk check (qty_base > 0),
  constraint stock_wastage_reason_chk check (
    reason in ('spoilage', 'spillage', 'expired', 'staff_meal')
  ),
  constraint stock_wastage_cost_chk check (cost_paise >= 0)
);

create index stock_wastage_restaurant_id_idx on public.stock_wastage (restaurant_id);

create table public.wastage_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  reason text not null,
  note text,
  photo_path text,
  cost_paise bigint not null,
  status text not null default 'pending',
  requested_by uuid not null references auth.users (id),
  approved_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wastage_requests_qty_chk check (qty_base > 0),
  constraint wastage_requests_reason_chk check (
    reason in ('spoilage', 'spillage', 'expired', 'staff_meal')
  ),
  constraint wastage_requests_cost_chk check (cost_paise >= 0),
  constraint wastage_requests_status_chk check (status in ('pending', 'approved'))
);

create index wastage_requests_restaurant_id_idx on public.wastage_requests (restaurant_id);

create trigger wastage_requests_touch_updated_at
before update on public.wastage_requests
for each row execute function app.touch_updated_at();

create view public.inventory_on_hand
with (security_invoker = true) as
select
  item.restaurant_id,
  item.id as item_id,
  coalesce(sum(movement.qty), 0) as on_hand
from public.inventory_items as item
left join public.stock_movements as movement on movement.item_id = item.id
group by item.restaurant_id, item.id;

alter table public.inventory_items enable row level security;
alter table public.recipes enable row level security;
alter table public.recipe_lines enable row level security;
alter table public.recipe_outputs enable row level security;
alter table public.stock_movements enable row level security;
alter table public.stock_counts enable row level security;
alter table public.stock_wastage enable row level security;
alter table public.wastage_requests enable row level security;

alter table public.inventory_items force row level security;
alter table public.recipes force row level security;
alter table public.recipe_lines force row level security;
alter table public.recipe_outputs force row level security;
alter table public.stock_movements force row level security;
alter table public.stock_counts force row level security;
alter table public.stock_wastage force row level security;
alter table public.wastage_requests force row level security;

create policy tenant_read on public.inventory_items
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.recipes
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.recipe_lines
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.recipe_outputs
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.stock_movements
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.stock_counts
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.stock_wastage
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.wastage_requests
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

grant select on table
  public.inventory_items,
  public.recipes,
  public.recipe_lines,
  public.recipe_outputs,
  public.stock_movements,
  public.stock_counts,
  public.stock_wastage,
  public.wastage_requests,
  public.inventory_on_hand
to authenticated;

revoke all on table
  public.inventory_items,
  public.recipes,
  public.recipe_lines,
  public.recipe_outputs,
  public.stock_movements,
  public.stock_counts,
  public.stock_wastage,
  public.wastage_requests,
  public.inventory_on_hand
from anon, public;

create or replace function app.parse_qty(p_text text, p_mode text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  qty numeric;
begin
  if p_mode = 'signed' then
    if p_text is null or p_text !~ '^-?[0-9]+(\.[0-9]{1,6})?$' then
      raise exception 'Enter a quantity' using errcode = '22023';
    end if;
  elsif p_text is null or p_text !~ '^[0-9]+(\.[0-9]{1,6})?$' then
    raise exception 'Enter a quantity' using errcode = '22023';
  end if;
  qty := p_text::numeric;
  if p_mode = 'positive' and qty <= 0 then
    raise exception 'Enter a quantity above zero' using errcode = '22023';
  end if;
  if p_mode = 'signed' and qty = 0 then
    raise exception 'Enter a quantity' using errcode = '22023';
  end if;
  if p_mode = 'nonnegative' and qty < 0 then
    raise exception 'Enter a quantity' using errcode = '22023';
  end if;
  return qty;
end;
$$;

create or replace function app.qty_text(p_qty numeric)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_qty = 0 then '0'
    when pg_catalog.strpos(p_qty::text, '.') = 0 then p_qty::text
    else pg_catalog.regexp_replace(
      pg_catalog.regexp_replace(p_qty::text, '0+$', ''),
      '\.$',
      ''
    )
  end;
$$;

create or replace function app.stock_gross(
  p_qty numeric,
  p_line_qty integer,
  p_wastage_bp integer
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select p_qty * p_line_qty * 10000::numeric / (10000 - p_wastage_bp);
$$;

create or replace function app.stock_on_hand(p_item_id uuid)
returns numeric
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(movement.qty), 0)
  from public.stock_movements as movement
  where movement.item_id = p_item_id;
$$;

create or replace function app.merge_delta(p_deltas jsonb, p_item uuid, p_qty numeric)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select pg_catalog.jsonb_set(
    coalesce(p_deltas, '{}'::jsonb),
    array[p_item::text],
    pg_catalog.to_jsonb(coalesce((p_deltas ->> p_item::text)::numeric, 0) + p_qty)
  );
$$;

create or replace function app.note_low_stock(p_item_id uuid, p_delta numeric)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  item public.inventory_items%rowtype;
  on_hand numeric;
  before_qty numeric;
begin
  if p_delta = 0 then
    return;
  end if;
  select * into item
  from public.inventory_items
  where id = p_item_id
  for update;
  if item.id is null then
    return;
  end if;
  on_hand := app.stock_on_hand(item.id);
  before_qty := on_hand - p_delta;
  if before_qty >= item.min_level and on_hand < item.min_level then
    insert into public.notifications (
      restaurant_id, user_id, action, title, body
    )
    select
      item.restaurant_id,
      staff.user_id,
      'low_stock',
      'Low stock',
      item.name || ' is at ' || app.qty_text(on_hand) || ' ' || item.base_unit
        || '. Minimum is ' || app.qty_text(item.min_level) || ' ' || item.base_unit || '.'
    from public.staff as staff
    where staff.restaurant_id = item.restaurant_id
      and staff.active
      and staff.role in ('owner'::public.staff_role, 'manager'::public.staff_role);
  end if;
end;
$$;

create or replace function app.note_deltas(p_deltas jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  item_key text;
begin
  if p_deltas is null or p_deltas = '{}'::jsonb then
    return;
  end if;
  for item_key in
    select ordered.key
    from pg_catalog.jsonb_object_keys(p_deltas) as ordered(key)
    order by ordered.key
  loop
    perform app.note_low_stock(item_key::uuid, (p_deltas ->> item_key)::numeric);
  end loop;
end;
$$;

create or replace function app.recipe_parts(
  p_restaurant_id uuid,
  p_menu_item_id uuid,
  p_variant_id uuid,
  p_addons jsonb,
  p_qty integer
)
returns table (item_id uuid, movement_type text, qty numeric)
language sql
stable
security definer
set search_path = ''
as $$
  with matched as (
    select recipe.id
    from public.recipes as recipe
    where recipe.restaurant_id = p_restaurant_id
      and (
        (p_variant_id is not null and recipe.variant_id = p_variant_id)
        or (
          recipe.menu_item_id = p_menu_item_id
          and recipe.variant_id is null
          and not exists (
            select 1
            from public.recipes as preferred
            where preferred.restaurant_id = p_restaurant_id
              and preferred.variant_id = p_variant_id
          )
        )
        or (
          recipe.addon_id is not null
          and recipe.addon_id in (
            select (addon.value ->> 'addon_id')::uuid
            from pg_catalog.jsonb_array_elements(coalesce(p_addons, '[]'::jsonb)) as addon(value)
            where addon.value ->> 'addon_id' ~* '^[0-9a-f-]{36}$'
          )
        )
      )
  ),
  parts as (
    select
      ingredient.item_id,
      'sale'::text as movement_type,
      -1 * app.stock_gross(ingredient.qty_base, p_qty, ingredient.wastage_bp) as qty
    from matched
    join public.recipe_lines as ingredient on ingredient.recipe_id = matched.id
    join public.inventory_items as stock_item
      on stock_item.id = ingredient.item_id
     and stock_item.restaurant_id = p_restaurant_id
    union all
    select
      output.item_id,
      'byproduct'::text,
      output.qty_base * p_qty
    from matched
    join public.recipe_outputs as output on output.recipe_id = matched.id
    join public.inventory_items as stock_item
      on stock_item.id = output.item_id
     and stock_item.restaurant_id = p_restaurant_id
  )
  select parts.item_id, parts.movement_type, sum(parts.qty)
  from parts
  group by parts.item_id, parts.movement_type
  having sum(parts.qty) <> 0;
$$;

create or replace function app.post_line_stock(p_line_id uuid, p_moment text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  line public.bill_lines%rowtype;
  moment text;
  posted record;
  deltas jsonb := '{}'::jsonb;
begin
  select * into line
  from public.bill_lines
  where id = p_line_id;
  if line.id is null or line.kind <> 'item'::public.bill_line_kind then
    return;
  end if;
  select restaurant.stock_deduct_on into moment
  from public.restaurants as restaurant
  where restaurant.id = line.restaurant_id;
  if moment is distinct from p_moment then
    return;
  end if;
  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, bill_line_id, reason, created_by
    )
    select
      line.restaurant_id,
      part.item_id,
      part.movement_type,
      part.qty,
      line.id,
      case when part.movement_type = 'byproduct' then 'By-product' else 'Recipe' end,
      (select auth.uid())
    from app.recipe_parts(
      line.restaurant_id,
      line.menu_item_id,
      line.variant_id,
      line.addon_snapshot,
      line.qty
    ) as part
    on conflict on constraint stock_movements_line_item_type_key do nothing
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
  end loop;
  perform app.note_deltas(deltas);
end;
$$;

create or replace function app.post_bill_stock(p_bill_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  line_id uuid;
begin
  for line_id in
    select line.id
    from public.bill_lines as line
    where line.bill_id = p_bill_id
      and line.kind = 'item'::public.bill_line_kind
  loop
    perform app.post_line_stock(line_id, 'settle');
  end loop;
end;
$$;

create or replace function app.reverse_bill_stock(p_bill_id uuid, p_type text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  posted record;
  deltas jsonb := '{}'::jsonb;
begin
  if p_type not in ('void', 'return') then
    raise exception 'That stock reversal is not recognised' using errcode = '22023';
  end if;
  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, bill_line_id, reason, created_by
    )
    select
      movement.restaurant_id,
      movement.item_id,
      p_type,
      -1 * sum(movement.qty),
      movement.bill_line_id,
      case when p_type = 'return' then 'Return' else 'Void' end,
      (select auth.uid())
    from public.stock_movements as movement
    join public.bill_lines as line on line.id = movement.bill_line_id
    where line.bill_id = p_bill_id
      and movement.movement_type in ('sale', 'byproduct')
    group by movement.restaurant_id, movement.item_id, movement.bill_line_id
    having sum(movement.qty) <> 0
    on conflict on constraint stock_movements_line_item_type_key do nothing
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
  end loop;
  perform app.note_deltas(deltas);
end;
$$;

create or replace function app.item_cost_paise(p_item_id uuid, p_qty numeric)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(round(
    p_qty * item.avg_cost_paise / item.conversion_factor
  )::bigint, 0)
  from public.inventory_items as item
  where item.id = p_item_id;
$$;

create or replace function app.lock_item(p_item_id uuid, p_restaurant_id uuid)
returns public.inventory_items
language plpgsql
security definer
set search_path = ''
as $$
declare
  item public.inventory_items%rowtype;
begin
  select * into item
  from public.inventory_items
  where id = p_item_id
    and restaurant_id = p_restaurant_id
  for update;
  if item.id is null then
    raise exception 'Item was not found' using errcode = 'P0002';
  end if;
  return item;
end;
$$;

create or replace function app.receive_stock(
  p_item_id uuid,
  p_purchase_qty text,
  p_total_cost_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  purchase_qty numeric;
  old_on numeric;
  new_on numeric;
  new_avg bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  if p_total_cost_paise is null or p_total_cost_paise < 0 then
    raise exception 'Enter a cost' using errcode = '22023';
  end if;
  purchase_qty := app.parse_qty(p_purchase_qty, 'positive');
  item := app.lock_item(p_item_id, actor.restaurant_id);
  old_on := app.stock_on_hand(item.id);
  new_on := old_on + purchase_qty * item.conversion_factor;
  if new_on = 0 then
    new_avg := round(p_total_cost_paise / purchase_qty)::bigint;
  else
    new_avg := round((
      (old_on * item.avg_cost_paise / item.conversion_factor) + p_total_cost_paise
    ) * item.conversion_factor / new_on)::bigint;
  end if;
  if new_avg < 0 then
    new_avg := 0;
  end if;
  update public.inventory_items
  set avg_cost_paise = new_avg
  where id = item.id;
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by
  )
  values (
    item.restaurant_id,
    item.id,
    'purchase',
    purchase_qty * item.conversion_factor,
    'Purchase',
    actor.user_id
  );
  perform app.note_low_stock(item.id, purchase_qty * item.conversion_factor);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.adjust_stock(
  p_item_id uuid,
  p_qty text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  movement_qty numeric;
  clean_reason text := btrim(coalesce(p_reason, ''));
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  if clean_reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  if char_length(clean_reason) > 200 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  movement_qty := app.parse_qty(p_qty, 'signed');
  item := app.lock_item(p_item_id, actor.restaurant_id);
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by
  )
  values (
    item.restaurant_id, item.id, 'adjustment', movement_qty, clean_reason, actor.user_id
  );
  perform app.note_low_stock(item.id, movement_qty);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.record_stock_count(
  p_item_id uuid,
  p_counted text,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  counted numeric;
  on_hand_qty numeric;
  variance numeric;
  clean_note text := btrim(coalesce(p_note, ''));
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  if char_length(clean_note) > 500 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  counted := app.parse_qty(p_counted, 'nonnegative');
  item := app.lock_item(p_item_id, actor.restaurant_id);
  on_hand_qty := app.stock_on_hand(item.id);
  variance := counted - on_hand_qty;
  insert into public.stock_counts (
    restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
  )
  values (
    item.restaurant_id,
    item.id,
    on_hand_qty,
    counted,
    variance,
    nullif(clean_note, ''),
    actor.user_id
  );
  if variance <> 0 then
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, reason, created_by
    )
    values (
      item.restaurant_id,
      item.id,
      'count',
      variance,
      coalesce(nullif(clean_note, ''), 'Physical count'),
      actor.user_id
    );
    perform app.note_low_stock(item.id, variance);
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.produce_batch(p_item_id uuid, p_qty text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  recipe_id uuid;
  batch_qty numeric;
  consumed bigint := 0;
  credit bigint := 0;
  output_value bigint;
  old_on numeric;
  new_on numeric;
  new_avg bigint;
  posted record;
  deltas jsonb := '{}'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  batch_qty := app.parse_qty(p_qty, 'positive');
  for posted in
    select locked.id
    from public.inventory_items as locked
    where locked.restaurant_id = actor.restaurant_id
      and (
        locked.id = p_item_id
        or locked.id in (
          select ingredient.item_id
          from public.recipe_lines as ingredient
          join public.recipes as recipe on recipe.id = ingredient.recipe_id
          where recipe.inventory_item_id = p_item_id
            and recipe.restaurant_id = actor.restaurant_id
          union
          select output.item_id
          from public.recipe_outputs as output
          join public.recipes as recipe on recipe.id = output.recipe_id
          where recipe.inventory_item_id = p_item_id
            and recipe.restaurant_id = actor.restaurant_id
        )
      )
    order by locked.id
    for update
  loop
    null;
  end loop;
  select * into item
  from public.inventory_items
  where id = p_item_id
    and restaurant_id = actor.restaurant_id;
  if item.id is null then
    raise exception 'Item was not found' using errcode = 'P0002';
  end if;
  if item.item_type <> 'semi_finished' then
    raise exception 'Only a semi-finished item has a production recipe'
      using errcode = '22023';
  end if;
  select recipe.id into recipe_id
  from public.recipes as recipe
  where recipe.inventory_item_id = item.id
    and recipe.restaurant_id = actor.restaurant_id;
  if recipe_id is null or not exists (
    select 1 from public.recipe_lines as ingredient where ingredient.recipe_id = recipe_id
  ) then
    raise exception 'This item has no production recipe' using errcode = 'P0002';
  end if;

  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, reason, created_by
    )
    select
      item.restaurant_id,
      ingredient.item_id,
      'production_consume',
      -1 * app.stock_gross(ingredient.qty_base, 1, ingredient.wastage_bp) * batch_qty,
      'Production',
      actor.user_id
    from public.recipe_lines as ingredient
    join public.inventory_items as stock_item
      on stock_item.id = ingredient.item_id
     and stock_item.restaurant_id = item.restaurant_id
    where ingredient.recipe_id = recipe_id
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
    consumed := consumed + app.item_cost_paise(posted.item_id, -1 * posted.qty);
  end loop;

  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, reason, created_by
    )
    select
      item.restaurant_id,
      output.item_id,
      'byproduct',
      output.qty_base * batch_qty,
      'By-product',
      actor.user_id
    from public.recipe_outputs as output
    join public.inventory_items as stock_item
      on stock_item.id = output.item_id
     and stock_item.restaurant_id = item.restaurant_id
    where output.recipe_id = recipe_id
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
    credit := credit + app.item_cost_paise(posted.item_id, posted.qty);
  end loop;

  output_value := greatest(consumed - credit, 0);
  old_on := app.stock_on_hand(item.id);
  new_on := old_on + batch_qty;
  if new_on = 0 then
    new_avg := 0;
  else
    new_avg := round((
      (old_on * item.avg_cost_paise / item.conversion_factor) + output_value
    ) * item.conversion_factor / new_on)::bigint;
  end if;
  if new_avg < 0 then
    new_avg := 0;
  end if;
  update public.inventory_items
  set avg_cost_paise = new_avg
  where id = item.id;
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by
  )
  values (item.restaurant_id, item.id, 'production_output', batch_qty, 'Production', actor.user_id);
  deltas := app.merge_delta(deltas, item.id, batch_qty);
  perform app.note_deltas(deltas);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.wastage_photo(p_path text, p_restaurant_id uuid)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  path text := nullif(btrim(coalesce(p_path, '')), '');
begin
  if path is null then
    return null;
  end if;
  if path !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp)$'
    or split_part(path, '/', 1) <> p_restaurant_id::text then
    raise exception 'Photo path is not valid' using errcode = '22023';
  end if;
  return path;
end;
$$;

create or replace function app.post_wastage(
  p_item public.inventory_items,
  p_qty numeric,
  p_reason text,
  p_note text,
  p_photo text,
  p_actor uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cost bigint;
begin
  cost := app.item_cost_paise(p_item.id, p_qty);
  insert into public.stock_wastage (
    restaurant_id, item_id, qty_base, reason, note, photo_path, cost_paise, created_by
  )
  values (
    p_item.restaurant_id, p_item.id, p_qty, p_reason, nullif(p_note, ''), p_photo, cost, p_actor
  );
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by
  )
  values (
    p_item.restaurant_id, p_item.id, 'wastage', -1 * p_qty, p_reason, p_actor
  );
  perform app.note_low_stock(p_item.id, -1 * p_qty);
end;
$$;

create or replace function app.record_wastage(
  p_item_id uuid,
  p_qty text,
  p_reason text,
  p_note text,
  p_photo_path text,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  movement_qty numeric;
  clean_note text := btrim(coalesce(p_note, ''));
  photo text;
  cost bigint;
  threshold bigint;
  approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_reason is null or p_reason not in ('spoilage', 'spillage', 'expired', 'staff_meal') then
    raise exception 'That wastage reason is not recognised' using errcode = '22023';
  end if;
  if char_length(clean_note) > 500 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  movement_qty := app.parse_qty(p_qty, 'positive');
  item := app.lock_item(p_item_id, actor.restaurant_id);
  photo := app.wastage_photo(p_photo_path, actor.restaurant_id);
  cost := app.item_cost_paise(item.id, movement_qty);
  select restaurant.wastage_approval_paise into threshold
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  if cost > threshold and actor.role <> 'owner'::public.staff_role then
    approver := case
      when actor.role in ('manager'::public.staff_role, 'inventory'::public.staff_role)
        then app.manager_approver(p_pin)
      else null
    end;
    if approver is null then
      insert into public.wastage_requests (
        restaurant_id, item_id, qty_base, reason, note, photo_path, cost_paise, requested_by
      )
      values (
        item.restaurant_id, item.id, movement_qty, p_reason, nullif(clean_note, ''), photo, cost, actor.user_id
      );
      return jsonb_build_object(
        'ok', true,
        'pending', true,
        'message', 'Waiting for a manager.'
      );
    end if;
  end if;
  perform app.post_wastage(item, movement_qty, p_reason, clean_note, photo, actor.user_id);
  return jsonb_build_object('ok', true, 'pending', false, 'message', 'Wastage recorded.');
end;
$$;

create or replace function app.approve_wastage(p_request_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  request public.wastage_requests%rowtype;
  item public.inventory_items%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if actor.role = 'manager'::public.staff_role and app.manager_approver(p_pin) is null then
    raise exception 'A manager PIN is required' using errcode = '42501';
  end if;
  select * into request
  from public.wastage_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null then
    raise exception 'This wastage request was not found' using errcode = 'P0002';
  end if;
  if request.status <> 'pending' then
    raise exception 'This wastage request is already decided' using errcode = '42501';
  end if;
  item := app.lock_item(request.item_id, actor.restaurant_id);
  perform app.post_wastage(
    item,
    request.qty_base,
    request.reason,
    coalesce(request.note, ''),
    request.photo_path,
    actor.user_id
  );
  update public.wastage_requests
  set status = 'approved', approved_by = actor.user_id
  where id = request.id;
  return jsonb_build_object('ok', true, 'message', 'Wastage recorded.');
end;
$$;

create or replace function app.inventory_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  );
  select jsonb_build_object(
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', item.id,
        'name', item.name,
        'itemType', item.item_type,
        'baseUnit', item.base_unit,
        'purchaseUnit', item.purchase_unit,
        'conversionFactor', app.qty_text(item.conversion_factor),
        'onHand', app.qty_text(coalesce(hand.on_hand, 0)),
        'minLevel', app.qty_text(item.min_level),
        'avgCostPaise', item.avg_cost_paise,
        'low', coalesce(hand.on_hand, 0) < item.min_level
      ) order by item.name)
      from public.inventory_items as item
      left join public.inventory_on_hand as hand on hand.item_id = item.id
      where item.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'counts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', counted.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'systemQty', app.qty_text(counted.system_qty),
        'countedQty', app.qty_text(counted.counted_qty),
        'varianceQty', app.qty_text(counted.variance_qty),
        'note', coalesce(counted.note, '')
      ) order by counted.created_at desc)
      from (
        select *
        from public.stock_counts
        where restaurant_id = actor.restaurant_id
        order by created_at desc
        limit 20
      ) as counted
      join public.inventory_items as item on item.id = counted.item_id
    ), '[]'::jsonb),
    'wastageByReason', coalesce((
      select jsonb_agg(jsonb_build_object(
        'reason', rolled.reason,
        'qty', app.qty_text(rolled.qty),
        'costPaise', rolled.cost_paise
      ) order by rolled.reason)
      from (
        select reason, sum(qty_base) as qty, sum(cost_paise) as cost_paise
        from public.stock_wastage
        where restaurant_id = actor.restaurant_id
        group by reason
      ) as rolled
    ), '[]'::jsonb),
    'pending', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', request.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'qty', app.qty_text(request.qty_base),
        'reason', request.reason,
        'costPaise', request.cost_paise,
        'note', coalesce(request.note, ''),
        'hasPhoto', request.photo_path is not null
      ) order by request.created_at)
      from public.wastage_requests as request
      join public.inventory_items as item on item.id = request.item_id
      where request.restaurant_id = actor.restaurant_id
        and request.status = 'pending'
    ), '[]'::jsonb)
  )
  into result;
  return result;
end;
$$;

create or replace function app.catalog_margins()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  select coalesce(jsonb_agg(jsonb_build_object(
    'variant_id', priced.variant_id,
    'item_id', priced.item_id,
    'price_paise', priced.price_paise,
    'cost_paise', priced.cost_paise,
    'margin_paise', case
      when priced.cost_paise is null then null
      else priced.price_paise - priced.cost_paise
    end
  )), '[]'::jsonb)
  into result
  from (
    select
      variant.id as variant_id,
      variant.item_id,
      variant.price_paise,
      (
        select case
          when not exists (
            select 1
            from public.recipes as recipe
            where recipe.restaurant_id = actor.restaurant_id
              and (
                recipe.variant_id = variant.id
                or (
                  recipe.menu_item_id = variant.item_id
                  and recipe.variant_id is null
                  and not exists (
                    select 1
                    from public.recipes as preferred
                    where preferred.restaurant_id = actor.restaurant_id
                      and preferred.variant_id = variant.id
                  )
                )
              )
          ) then null
          else coalesce(round(sum(
            -1 * part.qty * ingredient.avg_cost_paise / ingredient.conversion_factor
          ))::bigint, 0)
        end
        from app.recipe_parts(
          actor.restaurant_id,
          variant.item_id,
          variant.id,
          '[]'::jsonb,
          1
        ) as part
        join public.inventory_items as ingredient on ingredient.id = part.item_id
      ) as cost_paise
    from public.menu_item_variants as variant
    where variant.restaurant_id = actor.restaurant_id
  ) as priced;
  return result;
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
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set status = 'settled', settled_by = coalesce((select auth.uid()), bill.created_by)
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
    jsonb_build_object('status', 'settled', 'total_paise', bill.total_paise, 'paid_paise', captured)
  );
  perform app.post_bill_stock(bill.id);
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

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

create or replace function app.capture_kot_line()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  station uuid;
  ticket uuid;
  next_no integer;
begin
  if new.kind::text <> 'item' or new.menu_item_id is null or new.kitchen_hold then
    return new;
  end if;
  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on'
    and coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on' then
    raise exception 'Tickets are created only with a bill' using errcode = '42501';
  end if;
  select item.station_id into station
  from public.menu_items as item
  where item.id = new.menu_item_id
    and item.restaurant_id = new.restaurant_id;
  if station is null then
    raise exception 'Item has no station' using errcode = '23502';
  end if;
  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = new.bill_id
    and kot.station_id = station
    and exists (
      select 1
      from public.kot_items as item
      where item.kot_id = kot.id
        and item.status <> 'served'
    )
  order by kot.created_at desc
  limit 1;
  if ticket is null then
    select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
    from public.kots as kot
    where kot.restaurant_id = new.restaurant_id;
    insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
    values (new.restaurant_id, new.bill_id, station, next_no)
    returning id into ticket;
  end if;
  insert into public.kot_items (
    restaurant_id, kot_id, bill_line_id, station_id, status
  )
  values (new.restaurant_id, ticket, new.id, station, 'new');
  perform app.post_line_stock(new.id, 'kot');
  return new;
end;
$$;

create or replace function app.release_held_lines(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  held public.bill_lines%rowtype;
  station uuid;
  ticket uuid;
  next_no integer;
  previous text;
begin
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for held in
    select * from public.bill_lines
    where customer_order_id = p_order_id
      and kitchen_hold
      and kind = 'item'
  loop
    select item.station_id into station
    from public.menu_items as item
    where item.id = held.menu_item_id
      and item.restaurant_id = held.restaurant_id;
    if station is null then
      continue;
    end if;
    select kot.id into ticket
    from public.kots as kot
    where kot.bill_id = held.bill_id
      and kot.station_id = station
      and exists (
        select 1 from public.kot_items as kot_item
        where kot_item.kot_id = kot.id and kot_item.status <> 'served'
      )
    order by kot.created_at desc
    limit 1;
    if ticket is null then
      select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
      from public.kots as kot
      where kot.restaurant_id = held.restaurant_id;
      insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
      values (held.restaurant_id, held.bill_id, station, next_no)
      returning id into ticket;
    end if;
    insert into public.kot_items (
      restaurant_id, kot_id, bill_line_id, station_id, status
    )
    values (held.restaurant_id, ticket, held.id, station, 'new');
    perform app.post_line_stock(held.id, 'kot');
    update public.bill_lines set kitchen_hold = false where id = held.id;
  end loop;
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.parse_qty(text, text) from public, anon, authenticated, service_role;
revoke all on function app.qty_text(numeric) from public, anon, authenticated, service_role;
revoke all on function app.stock_gross(numeric, integer, integer) from public, anon, authenticated, service_role;
revoke all on function app.stock_on_hand(uuid) from public, anon, authenticated, service_role;
revoke all on function app.merge_delta(jsonb, uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.note_low_stock(uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.note_deltas(jsonb) from public, anon, authenticated, service_role;
revoke all on function app.recipe_parts(uuid, uuid, uuid, jsonb, integer) from public, anon, authenticated, service_role;
revoke all on function app.post_line_stock(uuid, text) from public, anon, authenticated, service_role;
revoke all on function app.post_bill_stock(uuid) from public, anon, authenticated, service_role;
revoke all on function app.reverse_bill_stock(uuid, text) from public, anon, authenticated, service_role;
revoke all on function app.item_cost_paise(uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.lock_item(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.wastage_photo(text, uuid) from public, anon, authenticated, service_role;
revoke all on function app.post_wastage(public.inventory_items, numeric, text, text, text, uuid) from public, anon, authenticated, service_role;

revoke all on function app.receive_stock(uuid, text, bigint) from public, anon;
revoke all on function app.adjust_stock(uuid, text, text) from public, anon;
revoke all on function app.record_stock_count(uuid, text, text) from public, anon;
revoke all on function app.produce_batch(uuid, text) from public, anon;
revoke all on function app.record_wastage(uuid, text, text, text, text, text) from public, anon;
revoke all on function app.approve_wastage(uuid, text) from public, anon;
revoke all on function app.inventory_snapshot() from public, anon;
revoke all on function app.catalog_margins() from public, anon;

grant execute on function app.receive_stock(uuid, text, bigint) to authenticated;
grant execute on function app.adjust_stock(uuid, text, text) to authenticated;
grant execute on function app.record_stock_count(uuid, text, text) to authenticated;
grant execute on function app.produce_batch(uuid, text) to authenticated;
grant execute on function app.record_wastage(uuid, text, text, text, text, text) to authenticated;
grant execute on function app.approve_wastage(uuid, text) to authenticated;
grant execute on function app.inventory_snapshot() to authenticated;
grant execute on function app.catalog_margins() to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'wastage',
  'wastage',
  false,
  2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy wastage_photos_read on storage.objects
for select to authenticated
using (
  bucket_id = 'wastage'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy wastage_photos_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'wastage'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

insert into public.inventory_items (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
select
  seed.id,
  seed.restaurant_id,
  seed.name,
  seed.item_type,
  seed.base_unit,
  seed.purchase_unit,
  seed.conversion_factor,
  seed.avg_cost_paise,
  seed.min_level
from (
  values
    (
      '11111111-1111-4111-8111-11111111f301'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f302'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f303'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f301'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f302'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f303'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    )
) as seed (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
where exists (
  select 1 from public.restaurants as restaurant
  where restaurant.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.recipes (id, restaurant_id, inventory_item_id)
select seed.id, seed.restaurant_id, seed.item_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid
    )
) as seed (id, restaurant_id, item_id)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.recipe_lines (id, restaurant_id, recipe_id, item_id, qty_base, wastage_bp)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, seed.qty_base, 0
from (
  values
    (
      '11111111-1111-4111-8111-11111111f321'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      50::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f321'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      50::numeric
    )
) as seed (id, restaurant_id, recipe_id, item_id, qty_base)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.recipe_outputs (id, restaurant_id, recipe_id, item_id, qty_base)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, 1
from (
  values
    (
      '11111111-1111-4111-8111-11111111f331'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f303'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f331'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f303'::uuid
    )
) as seed (id, restaurant_id, recipe_id, item_id)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.stock_movements (
  id, restaurant_id, item_id, movement_type, qty, reason, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, seed.movement_type, seed.qty, seed.reason, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f341'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '11111111-1111-4111-8111-11111111f342'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f341'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f342'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, movement_type, qty, reason, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_counts (
  id, restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 999, 999, 0, 'Opening count', seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f351'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f351'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_wastage (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 1, 'spoilage', 'Opening wastage', 8, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f361'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f361'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.wastage_requests (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, requested_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 2, 'expired', 'Opening request', 16, seed.requested_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f371'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f371'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'::uuid
    )
) as seed (id, restaurant_id, item_id, requested_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

notify pgrst, 'reload schema';
