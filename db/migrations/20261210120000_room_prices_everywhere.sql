-- The price of the room, on every way to order.
--
-- app.menu_price_paise looks for the room's own price, then the general
-- dine-in price, then the dish's price. Two functions did not pass the room,
-- so an item added to a table's open bill, and bills made for each counter,
-- ignored the room's price. Guests now also never pay a price they did not see,
-- and a dish is saved together with its price in each room.

-- ---------------------------------------------------------------------------
-- A dish and its prices, in one transaction.
-- ---------------------------------------------------------------------------

-- p_price_paise is for takeaway and for every room without its own price.
-- p_room_prices: [{"floor_id": uuid, "price_paise": 12000 or null}]. Null
-- removes the room's own price.
create function app.save_dish(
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
  p_sku text,
  p_price_paise bigint,
  p_room_prices jsonb
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  saved_item uuid;
  saved_variant uuid;
  room jsonb;
begin
  saved_item := app.save_menu_item(
    p_id, p_name, p_category_id, p_station_id, p_diet, p_hsn_code,
    p_tax_rate_bp, p_tax_inclusive, p_image_path, p_active, p_available, p_sku
  );
  saved_variant := app.save_variant(
    null, saved_item, 'Regular', p_price_paise, p_sku
  );
  for room in
    select value from jsonb_array_elements(coalesce(p_room_prices, '[]'::jsonb))
  loop
    perform app.set_room_price(
      (room->>'floor_id')::uuid, saved_variant, (room->>'price_paise')::bigint
    );
  end loop;
  -- The general dine-in price comes from an older version and has no screen.
  -- It would win over the price typed here, so it ends with this save.
  delete from public.price_list_items
  where restaurant_id = restaurant
    and variant_id = saved_variant
    and price_list_id in (
      select id from public.price_lists
      where restaurant_id = restaurant
        and order_type = 'dine_in'
        and floor_id is null
    );
  return jsonb_build_object('item_id', saved_item, 'variant_id', saved_variant);
end;
$$;

revoke all on function app.save_dish(
  uuid, text, uuid, uuid, public.diet_kind, text, integer, boolean, text,
  boolean, boolean, text, bigint, jsonb
) from public, anonymous;
grant execute on function app.save_dish(
  uuid, text, uuid, uuid, public.diet_kind, text, integer, boolean, text,
  boolean, boolean, text, bigint, jsonb
) to authenticated;

-- ---------------------------------------------------------------------------
-- Items added to an open bill.
-- ---------------------------------------------------------------------------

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

  -- The price of the room the bill is in, as for its first items.
  fresh := app.snapshot_lines(
    actor.restaurant_id,
    bill.order_type,
    p_lines,
    coalesce(
      bill.floor_id,
      (select floor_id from public.dining_tables where id = bill.table_id)
    )
  );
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

-- ---------------------------------------------------------------------------
-- One bill for each counter. Calls with six arguments still work.
-- ---------------------------------------------------------------------------

drop function app.place_counter_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]);

create or replace function app.place_counter_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[],
  p_floor_id uuid default null,
  p_service_area text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  snaps jsonb;
  station public.stations%rowtype;
  subset jsonb;
  composed jsonb;
  line jsonb;
  bill_id uuid;
  bill_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
  bills jsonb := '[]'::jsonb;
  first_bill jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if not exists (
    select 1
    from public.restaurants
    where id = actor.restaurant_id
      and bill_by_counter
  ) then
    return null;
  end if;
  if p_order_type = 'dine_in'
    and p_table_id is null
    and p_service_area is distinct from 'non_ac'
  then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;

  snaps := app.snapshot_lines(
    actor.restaurant_id, p_order_type, p_lines, p_floor_id
  );
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  for station in
    select distinct on (item.station_id) station_row.*
    from jsonb_array_elements(snaps) as snap (line)
    join public.menu_items as item
      on item.id = (snap.line->>'menu_item_id')::uuid
    join public.stations as station_row on station_row.id = item.station_id
    order by item.station_id, station_row.name
  loop
    select coalesce(jsonb_agg(snap.line), '[]'::jsonb) into subset
    from jsonb_array_elements(snaps) as snap (line)
    join public.menu_items as item
      on item.id = (snap.line->>'menu_item_id')::uuid
    where item.station_id = station.id;

    composed := app.compose_bill(
      actor.restaurant_id, actor.role, subset, p_discount_ids
    );
    bill_no := app.allocate_bill_no(
      actor.restaurant_id, p_terminal_id, opened_at, station.id
    );
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
      subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
      terminal_id, business_date, discount_rule_ids, created_by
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
        'station_id', station.id,
        'total_paise', (composed->>'total_paise')::bigint
      )
    );

    bills := bills || jsonb_build_array(jsonb_build_object(
      'id', bill_id,
      'bill_no', bill_no,
      'station_id', station.id,
      'status', 'open',
      'total_paise', (composed->>'total_paise')::bigint
    ));
    if first_bill is null then
      first_bill := jsonb_build_object(
        'id', bill_id,
        'bill_no', bill_no,
        'status', 'open',
        'subtotal_paise', (composed->>'subtotal_paise')::bigint,
        'discount_paise', (composed->>'discount_paise')::bigint,
        'tax_breakup', composed->'tax_breakup',
        'round_off_paise', (composed->>'round_off_paise')::bigint,
        'total_paise', (composed->>'total_paise')::bigint
      );
    end if;
  end loop;

  perform app.restore_bill_write(previous);
  if first_bill is null then
    raise exception 'Check the items and try again' using errcode = '22023';
  end if;
  return first_bill || jsonb_build_object('bills', bills);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.place_counter_order(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid, text
) from public, anonymous, authenticated;

CREATE OR REPLACE FUNCTION app.place_order(p_table_id uuid, p_order_type order_type, p_lines jsonb, p_customer_id uuid, p_terminal_id uuid, p_discount_ids uuid[], p_floor_id uuid DEFAULT NULL::uuid, p_service_area text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  area text;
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

  if p_service_area is not null and p_service_area not in ('ac', 'non_ac') then
    raise exception 'Unknown service area' using errcode = '22023';
  end if;
  -- A table belongs to one room, and the room is AC or Non-AC.
  if p_table_id is not null
    and p_service_area is not null
    and p_service_area is distinct from (
      case when room.service_mode = 'counter' then 'non_ac' else 'ac' end
    )
  then
    raise exception 'That table is in another room' using errcode = '23514';
  end if;
  -- Dine-in in the AC room needs a table. Non-AC needs neither a room nor
  -- a table: it is chosen at checkout like Takeaway.
  if p_order_type = 'dine_in'
    and p_table_id is null
    and room.service_mode is distinct from 'counter'
    and p_service_area is distinct from 'non_ac'
  then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  area := case
    when p_order_type <> 'dine_in' then null
    when room.service_mode = 'counter' or p_service_area = 'non_ac' then 'non_ac'
    when p_table_id is not null then 'ac'
  end;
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
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids,
    room.id, area
  );
  if split_bills is not null then
    if room.id is not null or area is not null then
      previous := app.with_bill_write(
        pg_catalog.current_setting('app.bill_write', true)
      );
      update public.bills
      set floor_id = room.id, service_area = area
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
    service_area,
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
    area,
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
$function$;

-- ---------------------------------------------------------------------------
-- A guest's order.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION app.place_customer_order(p_qr_token text, p_lines jsonb, p_ip text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  owner_id uuid;
  open_bill public.bills%rowtype;
  composed jsonb;
  fresh jsonb;
  existing jsonb;
  kept_ids uuid[];
  line jsonb;
  opened_bill uuid;
  bill_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
  order_row public.customer_orders%rowtype;
  hold boolean;
begin
  seated := app.customer_table(p_qr_token);
  perform app.consume_customer_rate('order-token:' || p_qr_token, 8);
  perform app.consume_customer_rate('order-ip:' || left(coalesce(p_ip, 'local'), 64), 20);
  select * into seated
  from public.dining_tables
  where public.dining_tables.id = seated.id
    and qr_token = p_qr_token
    and active
  for update;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;

  select * into restaurant from public.restaurants where id = seated.restaurant_id;
  select staff.user_id into owner_id
  from public.staff as staff
  where staff.restaurant_id = seated.restaurant_id
    and staff.role = 'owner'
    and staff.active
  limit 1;
  if owner_id is null then
    raise exception 'This restaurant cannot take an order yet' using errcode = '42501';
  end if;
  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'customer_order'
  ) then
    return jsonb_build_object('error', 'Too many requests. Wait a moment and try again.');
  end if;

  select * into open_bill
  from public.bills
  where restaurant_id = seated.restaurant_id
    and table_id = seated.id
    and status = 'open'
  order by created_at
  limit 1
  for update;

  -- The guest's phone says which price it showed for each line. If the menu
  -- changed since, nothing is ordered and the phone loads the new prices.
  fresh := app.snapshot_lines(
    seated.restaurant_id, 'dine_in', p_lines, seated.floor_id
  );
  if exists (
    select 1
    from jsonb_array_elements(p_lines) with ordinality as asked (line, position)
    join jsonb_array_elements(fresh) with ordinality as priced (line, position)
      using (position)
    where asked.line ? 'seen_unit_paise'
      and asked.line->>'seen_unit_paise' is distinct from (
        (priced.line->>'unit_price_paise')::bigint
        + (priced.line->>'addon_unit_paise')::bigint
      )::text
  ) then
    return jsonb_build_object(
      'error', 'Prices changed. Please check your order.',
      'code', 'prices_changed'
    );
  end if;

  hold := restaurant.approve_customer_orders;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  perform set_config('app.kitchen_hold', case when hold then 'on' else 'off' end, true);
  perform set_config('app.kot_source', 'customer_qr', true);

  if open_bill.id is not null then
    fresh := app.snapshot_lines(
      seated.restaurant_id, 'dine_in', p_lines, seated.floor_id
    );
    select coalesce(array_agg(item_line.id), '{}'::uuid[])
    into kept_ids
    from public.bill_lines as item_line
    where item_line.bill_id = open_bill.id
      and item_line.kind = 'item';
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
    where item_line.bill_id = open_bill.id
      and item_line.kind = 'item';
    composed := app.compose_bill(
      seated.restaurant_id,
      'cashier'::public.staff_role,
      existing || fresh,
      open_bill.discount_rule_ids
    );
    delete from public.bill_lines
    where bill_id = open_bill.id
      and kind <> 'item';
    for line in select value from jsonb_array_elements(composed->'lines')
    loop
      if line->>'kind' <> 'item' then
        perform app.insert_composed_line(seated.restaurant_id, open_bill.id, line);
      elsif nullif(line->>'id', '') is not null then
        update public.bill_lines
        set
          line_discount_paise = (line->>'line_discount_paise')::bigint,
          tax_paise = (line->>'tax_paise')::bigint,
          line_total_paise = (line->>'line_total_paise')::bigint,
          sort_order = (line->>'sort_order')::integer
        where id = (line->>'id')::uuid
          and bill_id = open_bill.id
          and kind = 'item';
      else
        perform app.insert_composed_line(seated.restaurant_id, open_bill.id, line);
      end if;
    end loop;
    insert into public.customer_orders (
      restaurant_id, table_id, bill_id, order_ref, status
    )
    values (
      seated.restaurant_id,
      seated.id,
      open_bill.id,
      pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
      case when hold then 'waiting' else 'accepted' end
    )
    returning * into order_row;
    update public.bill_lines as written
    set customer_order_id = order_row.id
    where written.bill_id = open_bill.id
      and written.kind = 'item'
      and not (written.id = any(kept_ids));
    update public.bills
    set
      subtotal_paise = (composed->>'subtotal_paise')::bigint,
      discount_paise = (composed->>'discount_paise')::bigint,
      tax_breakup = composed->'tax_breakup',
      round_off_paise = (composed->>'round_off_paise')::bigint,
      total_paise = (composed->>'total_paise')::bigint
    where id = open_bill.id;
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      seated.restaurant_id,
      open_bill.id,
      owner_id,
      'items_added',
      jsonb_build_object(
        'status', 'open',
        'total_paise', open_bill.total_paise
      ),
      jsonb_build_object(
        'status', 'open',
        'total_paise', (composed->>'total_paise')::bigint,
        'source', 'customer'
      ),
      'Customer added to the open bill'
    );
    perform set_config('app.kitchen_hold', 'off', true);
    perform set_config('app.kot_source', '', true);
    perform app.restore_bill_write(previous);
    return app.customer_order_view(order_row);
  end if;

  composed := app.compose_bill(
    seated.restaurant_id,
    'cashier'::public.staff_role,
    app.snapshot_lines(seated.restaurant_id, 'dine_in', p_lines, seated.floor_id),
    '{}'::uuid[]
  );
  zone := restaurant.timezone;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(seated.restaurant_id, null, opened_at, null);
  insert into public.bills (
    restaurant_id, bill_no, fy, order_type, table_id, floor_id, service_area, status,
    subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
    business_date, discount_rule_ids, created_by
  )
  values (
    seated.restaurant_id, bill_no, year_label, 'dine_in', seated.id, seated.floor_id, 'ac', 'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    (opened_at at time zone zone)::date,
    '{}'::uuid[],
    owner_id
  )
  returning id into opened_bill;
  insert into public.customer_orders (
    restaurant_id, table_id, bill_id, order_ref, status
  )
  values (
    seated.restaurant_id,
    seated.id,
    opened_bill,
    pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    case when hold then 'waiting' else 'accepted' end
  )
  returning * into order_row;
  for line in select value from jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(seated.restaurant_id, opened_bill, line);
  end loop;
  update public.bill_lines as written
  set customer_order_id = order_row.id
  where written.bill_id = opened_bill
    and written.customer_order_id is null;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, after, reason
  )
  values (
    seated.restaurant_id,
    opened_bill,
    owner_id,
    'placed',
    jsonb_build_object(
      'status', 'open',
      'total_paise', (composed->>'total_paise')::bigint,
      'source', 'customer'
    ),
    'Customer order'
  );
  perform set_config('app.kitchen_hold', 'off', true);
  perform set_config('app.kot_source', '', true);
  perform app.restore_bill_write(previous);
  return app.customer_order_view(order_row);
exception
  when others then
    perform set_config('app.kitchen_hold', 'off', true);
    perform set_config('app.kot_source', '', true);
    perform app.restore_bill_write('off');
    raise;
end;
$function$;
