-- Room prices: the AC hall can charge its own item prices.
--
-- A price list may belong to a room (floor). A line is priced from the
-- room's list first, then the order type's list, then the item's base price.
-- All of it happens here in Postgres; the POS only shows the server quote.

alter table public.price_lists
  add column floor_id uuid references public.floors (id);

create index price_lists_floor_id_idx on public.price_lists (floor_id);

-- One base list per order type, and one list per order type and room.
alter table public.price_lists
  drop constraint price_lists_order_type_unique;

create unique index price_lists_base_unique
  on public.price_lists (restaurant_id, order_type)
  where floor_id is null;

create unique index price_lists_room_unique
  on public.price_lists (restaurant_id, order_type, floor_id)
  where floor_id is not null;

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
    on conflict (restaurant_id, order_type) where floor_id is null
    do nothing;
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
    and order_type = p_order_type
    and floor_id is null;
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
        and pl.floor_id is null
        and pl.active
        and pli.variant_id is not distinct from p_variant_id
        and pli.addon_id is not distinct from p_addon_id
      limit 1
    ),
    p_base_paise
  );
$$;

drop function app.menu_price_paise(uuid, public.order_type, uuid, uuid, bigint);

create or replace function app.menu_price_paise(
  p_restaurant_id uuid,
  p_order_type public.order_type,
  p_variant_id uuid,
  p_addon_id uuid,
  p_base_paise bigint,
  p_floor_id uuid default null
)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      -- The room's own price, such as the AC hall.
      select pli.price_paise
      from public.price_list_items as pli
      join public.price_lists as pl on pl.id = pli.price_list_id
      where p_floor_id is not null
        and pl.restaurant_id = p_restaurant_id
        and pli.restaurant_id = p_restaurant_id
        and pl.order_type = p_order_type
        and pl.floor_id = p_floor_id
        and pl.active
        and pli.variant_id is not distinct from p_variant_id
        and pli.addon_id is not distinct from p_addon_id
      limit 1
    ),
    (
      select pli.price_paise
      from public.price_list_items as pli
      join public.price_lists as pl on pl.id = pli.price_list_id
      where pl.restaurant_id = p_restaurant_id
        and pli.restaurant_id = p_restaurant_id
        and pl.order_type = p_order_type
        and pl.floor_id is null
        and pl.active
        and pli.variant_id is not distinct from p_variant_id
        and pli.addon_id is not distinct from p_addon_id
      limit 1
    ),
    p_base_paise
  );
$$;

revoke all on function app.menu_price_paise(
  uuid, public.order_type, uuid, uuid, bigint, uuid
) from public;

drop function app.snapshot_lines(uuid, public.order_type, jsonb);

create or replace function app.snapshot_lines(
  p_restaurant_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_floor_id uuid default null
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
        p_restaurant_id, p_order_type, null, addon.id, addon.price_paise,
        p_floor_id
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
          p_restaurant_id, p_order_type, variant.id, null, variant.price_paise,
          p_floor_id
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

revoke all on function app.snapshot_lines(uuid, public.order_type, jsonb, uuid)
  from public;

drop function app.preview_bill(jsonb, public.order_type, uuid[], uuid);

create or replace function app.preview_bill(
  p_lines jsonb,
  p_order_type public.order_type,
  p_discount_ids uuid[],
  p_customer_id uuid default null,
  p_floor_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  chosen uuid[];
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_customer_id is not null and not exists (
    select 1
    from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_floor_id is not null and not exists (
    select 1
    from public.floors
    where id = p_floor_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Room was not found' using errcode = 'P0002';
  end if;
  if actor.role = 'captain' and coalesce(cardinality(p_discount_ids), 0) > 0 then
    raise exception 'A captain cannot discount' using errcode = '42501';
  end if;
  if actor.role = 'captain' then
    chosen := '{}'::uuid[];
  else
    chosen := app.membership_discount_ids(
      actor.restaurant_id,
      p_customer_id,
      p_discount_ids
    );
  end if;
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines, p_floor_id),
    chosen
  ) || jsonb_build_object('order_type', p_order_type);
end;
$$;

revoke all on function app.preview_bill(
  jsonb, public.order_type, uuid[], uuid, uuid
) from public, anon;
grant execute on function app.preview_bill(
  jsonb, public.order_type, uuid[], uuid, uuid
) to authenticated, service_role;

create or replace function app.place_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[],
  p_floor_id uuid default null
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
  split_bills jsonb;
  room public.floors%rowtype;
  table_floor uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_table_id is not null then
    select floor_id into table_floor
    from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id;
    if not found then
      raise exception 'Table was not found' using errcode = 'P0002';
    end if;
  end if;

  -- The room: given, or the table's. A Non-AC (counter) room seats guests
  -- without tables; an AC (table) room needs one for dine-in.
  if p_floor_id is not null then
    select * into room
    from public.floors
    where id = p_floor_id and restaurant_id = actor.restaurant_id;
    if not found then
      raise exception 'Room was not found' using errcode = 'P0002';
    end if;
    if p_table_id is not null and table_floor is distinct from room.id then
      raise exception 'That table is in another room' using errcode = '23514';
    end if;
  elsif table_floor is not null then
    select * into room from public.floors where id = table_floor;
  end if;

  if room.service_mode = 'counter' and p_table_id is not null then
    raise exception 'Non-AC bills have no table' using errcode = '23514';
  end if;
  if p_order_type = 'dine_in'
    and p_table_id is null
    and room.service_mode is distinct from 'counter'
  then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  if p_customer_id is not null and not exists (
    select 1 from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  if actor.role = 'captain' and coalesce(cardinality(p_discount_ids), 0) > 0 then
    raise exception 'A captain cannot discount' using errcode = '42501';
  end if;
  if actor.role = 'captain' then
    p_discount_ids := '{}'::uuid[];
  else
    p_discount_ids := app.membership_discount_ids(
      actor.restaurant_id,
      p_customer_id,
      p_discount_ids
    );
  end if;

  split_bills := app.place_counter_order(
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids
  );
  if split_bills is not null then
    if room.id is not null then
      previous := app.with_bill_write(
        pg_catalog.current_setting('app.bill_write', true)
      );
      update public.bills
      set floor_id = room.id
      where restaurant_id = actor.restaurant_id
        and id in (
          select (entry->>'id')::uuid
          from jsonb_array_elements(
            coalesce(split_bills->'bills', '[]'::jsonb)
          ) as entry
        );
      perform app.restore_bill_write(previous);
    end if;
    return split_bills;
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines, room.id),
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
    floor_id,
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
    room.id,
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

-- Sets or clears one item's price in a room (dine-in there).
create or replace function app.set_room_price(
  p_floor_id uuid,
  p_variant_id uuid,
  p_price_paise bigint
)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  room_name text;
  list_id uuid;
begin
  select name into room_name
  from public.floors
  where id = p_floor_id and restaurant_id = restaurant;
  if not found then
    raise exception 'Room was not found' using errcode = 'P0002';
  end if;
  if not exists (
    select 1 from public.menu_item_variants
    where id = p_variant_id and restaurant_id = restaurant
  ) then
    raise exception 'Item was not found' using errcode = 'P0002';
  end if;

  select id into list_id
  from public.price_lists
  where restaurant_id = restaurant
    and order_type = 'dine_in'
    and floor_id = p_floor_id;

  if p_price_paise is null then
    if list_id is not null then
      delete from public.price_list_items
      where price_list_id = list_id and variant_id = p_variant_id;
    end if;
    return;
  end if;
  if p_price_paise < 0 then
    raise exception 'Price must be zero or more' using errcode = '23514';
  end if;

  if list_id is null then
    insert into public.price_lists (restaurant_id, order_type, name, floor_id)
    values (restaurant, 'dine_in', room_name, p_floor_id)
    returning id into list_id;
  end if;

  insert into public.price_list_items (
    restaurant_id, price_list_id, variant_id, price_paise
  )
  values (restaurant, list_id, p_variant_id, p_price_paise)
  on conflict (price_list_id, variant_id) do update
  set price_paise = excluded.price_paise;
end;
$$;

-- Sets every active item's room price to its base price plus a percentage
-- (basis points; 1000 = 10%), rounded half up to the paisa. Returns the
-- number of items priced.
create or replace function app.set_room_prices_from_base(
  p_floor_id uuid,
  p_percent_bp integer
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  variant record;
  priced integer := 0;
begin
  if p_percent_bp is null or p_percent_bp < -10000 or p_percent_bp > 100000 then
    raise exception 'Percentage must be between -100%% and 1000%%'
      using errcode = '23514';
  end if;
  for variant in
    select id, price_paise
    from public.menu_item_variants
    where restaurant_id = restaurant and active
  loop
    perform app.set_room_price(
      p_floor_id,
      variant.id,
      (variant.price_paise * (10000 + p_percent_bp) + 5000) / 10000
    );
    priced := priced + 1;
  end loop;
  return priced;
end;
$$;

revoke all on function app.set_room_price(uuid, uuid, bigint) from public;
revoke all on function app.set_room_prices_from_base(uuid, integer) from public;
grant execute on function app.set_room_price(uuid, uuid, bigint)
  to authenticated, service_role;
grant execute on function app.set_room_prices_from_base(uuid, integer)
  to authenticated, service_role;

notify pgrst, 'reload schema';
