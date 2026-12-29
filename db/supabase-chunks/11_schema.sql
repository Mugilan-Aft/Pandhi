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