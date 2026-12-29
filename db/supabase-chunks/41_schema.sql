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
) from public, anon, authenticated;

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

-- >>> 20261211100000_people_without_pins.sql
-- People sign in with email and password only. The 4 to 6 digit PIN goes away.
--
-- A new person needs no PIN. The owner's screens ask for the owner's password,
-- which Neon Auth checks; the limit on wrong ones is kept here. Nothing is
-- removed: staff.pin_hash stays, and a till that still sends a PIN works.

create or replace function app.create_staff_member(
  p_user_id uuid,
  p_display_name text,
  p_role public.staff_role,
  p_pin text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
  clean_name text;
  saved_id uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can add staff' using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    raise exception 'restaurant not found' using errcode = '42501';
  end if;

  clean_name := nullif(left(btrim(coalesce(p_display_name, '')), 80), '');
  if clean_name is null then
    raise exception 'Enter a name' using errcode = '23514';
  end if;

  -- p_pin comes only from older tills. It is not stored.
  insert into public.staff (restaurant_id, user_id, display_name, role, active)
  values (restaurant, p_user_id, clean_name, p_role, true)
  returning id into saved_id;

  return saved_id;
end;
$$;

-- Counts wrong passwords for the owner's screens: 5 in 10 minutes, with the
-- wrong PINs of older tills. Called with p_ok null it only asks; with true or
-- false it notes the answer Neon Auth gave. Only the app's own server may
-- call it: a browser could note a success for itself.
create function app.password_check(p_user_id uuid, p_ok boolean default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
  failures integer;
begin
  select restaurant_id into restaurant
  from public.staff
  where user_id = p_user_id and active;
  if restaurant is null then
    return false;
  end if;
  if p_ok is not null then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, p_user_id, p_ok);
  end if;
  select count(*) into failures
  from app.pin_attempts
  where restaurant_id = restaurant
    and caller_user_id = p_user_id
    and succeeded = false
    and created_at > pg_catalog.now() - interval '10 minutes';
  return failures < 5;
end;
$$;

revoke all on function app.password_check(uuid, boolean)
  from public, anon, authenticated;

-- >>> 20261211110000_approvals_without_pins.sql
-- No PIN for approvals or attendance. Who may do something is decided by who
-- is signed in, always with a reason and always in the log.
--
--   Discount marked for approval: owner and manager apply it; a cashier asks.
--   Edit, delete, return, refund: owner and manager, with a reason.
--   UPI without a UTR:            a reason.
--   Wastage above the limit:      owner and manager record it; others ask.
--   Bill changed after its print: print again and give a reason.
--
-- Nothing is removed. Every function keeps its PIN parameter for tills on
-- 0.4.0 and ignores it. restaurants.approval_policy and staff.pin_hash stay.

-- 1. The owner's switches count no more. Functions that still ask get "no".
create or replace function app.approval_required(p_restaurant_id uuid, p_action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select false;
$$;

-- 2. Discounts: a cashier asks, a manager answers from their own sign-in.
create table public.discount_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  rule_id uuid not null references public.discount_rules (id),
  -- The till's own name for the open order, so the answer finds it.
  order_ref text not null check (char_length(order_ref) between 1 and 80),
  subtotal_paise bigint not null check (subtotal_paise >= 0),
  reason text not null check (btrim(reason) <> ''),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'declined', 'used')),
  requested_by uuid not null references auth.users (id),
  resolved_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index discount_requests_restaurant_idx
  on public.discount_requests (restaurant_id, created_at desc);
create index discount_requests_rule_idx on public.discount_requests (rule_id);
create index discount_requests_requested_by_idx
  on public.discount_requests (requested_by, status);

create trigger discount_requests_touch_updated_at
before update on public.discount_requests
for each row execute function app.touch_updated_at();

alter table public.discount_requests enable row level security;
alter table public.discount_requests force row level security;

create policy tenant_read on public.discount_requests
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (
    (select app.has_role('owner'::public.staff_role, 'manager'::public.staff_role))
    or (
      (select app.has_role('cashier'::public.staff_role))
      and requested_by = (select auth.uid())
    )
  )
);

revoke all on table public.discount_requests from public, anon, authenticated;
grant select on table public.discount_requests to authenticated;

alter table app.discount_approvals
  add column request_id uuid references public.discount_requests (id),
  add column bill_id uuid references public.bills (id);

-- A written reason: three letters in any language, at most 200 characters.
create function app.clean_reason(p_reason text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when char_length(btrim(p_reason)) <= 200
      and char_length(
        regexp_replace(p_reason, '[[:space:][:punct:][:digit:]]', '', 'g')
      ) >= 3
    then btrim(p_reason)
  end;
$$;

revoke all on function app.clean_reason(text) from public, anon, authenticated;

create function app.request_discount(
  p_rule_id uuid,
  p_order_ref text,
  p_subtotal_paise bigint,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  rule public.discount_rules%rowtype;
  reason text := app.clean_reason(p_reason);
  saved uuid;
  notices jsonb;
begin
  actor := app.billing_actor('cashier'::public.staff_role);
  if reason is null then
    raise exception 'Say why, in at least 3 letters' using errcode = '23514';
  end if;
  select * into rule
  from public.discount_rules
  where id = p_rule_id
    and restaurant_id = actor.restaurant_id
    and active
    and requires_manager_approval;
  if rule.id is null then
    raise exception 'Discount was not found' using errcode = 'P0002';
  end if;

  -- One at a time for a cashier, so a double click asks once.
  perform 1 from public.staff where id = actor.id for update;
  select id into saved
  from public.discount_requests
  where restaurant_id = actor.restaurant_id
    and requested_by = actor.user_id
    and rule_id = rule.id
    and order_ref = p_order_ref
    and status = 'pending'
    and created_at > pg_catalog.now() - interval '2 hours';
  if saved is not null then
    return jsonb_build_object('id', saved, 'notifications', '[]'::jsonb);
  end if;
  if (
    select count(*) from public.discount_requests
    where restaurant_id = actor.restaurant_id
      and requested_by = actor.user_id
      and created_at > pg_catalog.now() - interval '10 minutes'
  ) >= 20 then
    raise exception 'Too many requests. Wait a few minutes.' using errcode = '42501';
  end if;

  insert into public.discount_requests (
    restaurant_id, rule_id, order_ref, subtotal_paise, reason, requested_by
  )
  values (
    actor.restaurant_id, rule.id, p_order_ref, p_subtotal_paise, reason, actor.user_id
  )
  returning id into saved;
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    null,
    'discount_requested',
    'Discount requested',
    coalesce(nullif(btrim(actor.display_name), ''), 'A cashier')
      || ' asks for ' || rule.name || '. ' || reason,
    p_subtotal_paise
  );
  return jsonb_build_object('id', saved, 'notifications', notices);
end;
$$;

revoke all on function app.request_discount(uuid, text, bigint, text)
  from public, anon;
grant execute on function app.request_discount(uuid, text, bigint, text)
  to authenticated;