-- >>> 20261205100100_non_ac_in_reports.sql
-- Reports: a Non-AC bill has no table; the bulk bill list names it
-- "Non-AC" where a table bill shows its table.

CREATE OR REPLACE FUNCTION app.bulk_settled_bills(p_from date, p_to date, p_terminal_id uuid, p_staff_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'legalName', restaurant.legal_name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'phone', restaurant.phone,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'businessDate' desc, page.item->>'billNo' desc)
      from (
        select jsonb_build_object(
          'billId', settled.bill_id,
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'tableName', case
            when bill.service_area = 'non_ac' then 'Non-AC'
            else tbl.name
          end,
          'note', bill.note,
          'subtotalPaise', bill.subtotal_paise,
          'roundOffPaise', bill.round_off_paise,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'kind', line.kind,
              'name', line.item_name,
              'variant', line.variant_name,
              'note', line.note,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb),
          'payments', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', pay.id,
              'method', pay.method,
              'amountPaise', pay.amount_paise,
              'providerPaymentId', pay.provider_payment_id
            ) order by pay.created_at)
            from public.payments as pay
            where pay.bill_id = settled.bill_id
              and pay.status = 'captured'
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bills as bill on bill.id = settled.bill_id
        left join public.dining_tables as tbl on tbl.id = bill.table_id
        order by settled.business_date desc, settled.bill_no desc
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$function$;

-- >>> 20261205110000_qr_ac_only_kot_source.sql
-- AC-only QR ordering, and a kitchen screen that shows QR orders only.
--
-- QR: every public QR function (menu, order, order status, call staff,
-- feedback, bill request, table and open-bill lookups) goes through
-- app.customer_table, which now refuses inactive tables and tables outside
-- an AC (table service) room with "QR ordering is available in the AC room only.". The QR menu and QR orders
-- use the AC room's own prices.
--
-- KDS: kots.source says where a ticket came from: customer_qr, counter or
-- captain. Tickets are still created for every order (stock and reports
-- use them); kot_board, which the kitchen screen reads, shows only QR
-- tickets unless the restaurant turns on "Show counter orders on the
-- kitchen screen".
--
-- Functions that insert into public.kots: app.capture_kot_line (trigger on
-- bill_lines) and app.release_held_lines. The source is set by
-- app.place_customer_order (customer_qr) and app.captain_send (captain);
-- everything else is counter.

alter table public.restaurants
  add column if not exists kds_show_counter_orders boolean not null default false,
  add column if not exists print_counter_kot boolean not null default true;

comment on column public.restaurants.kds_show_counter_orders is
  'Show counter and captain tickets on the kitchen screen, not only QR orders.';
comment on column public.restaurants.print_counter_kot is
  'Print a kitchen slip when a counter order is paid.';

alter table public.kots
  add column if not exists source text not null default 'counter'
    check (source in ('customer_qr', 'counter', 'captain'));

comment on column public.kots.source is
  'Where the ticket came from: customer_qr (QR menu), counter or captain.';

create index if not exists kots_restaurant_source_idx
  on public.kots (restaurant_id, source);

-- Existing tickets: QR when any of their lines came from a customer order.
update public.kots as kot
set source = 'customer_qr'
where exists (
  select 1
  from public.kot_items as item
  join public.bill_lines as line on line.id = item.bill_line_id
  where item.kot_id = kot.id
    and line.customer_order_id is not null
);

CREATE OR REPLACE FUNCTION app.customer_table(p_qr_token text)
 RETURNS dining_tables
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  -- QR menu, ordering, call staff and bill requests: active tables in an
  -- AC (table service) room only. Nothing about the table is returned.
  if not seated.active or exists (
    select 1 from public.floors as room
    where room.id = seated.floor_id
      and room.service_mode is distinct from 'table'
  ) then
    raise exception 'QR ordering is available in the AC room only.' using errcode = '42501';
  end if;
  return seated;
end;
$function$;

CREATE OR REPLACE FUNCTION app.open_bill_for_token(p_qr_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
  bill public.bills%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  perform app.customer_table(p_qr_token);
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  if not app.razorpay_enabled(seated.restaurant_id) then
    raise exception 'Razorpay is not enabled' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where table_id = seated.id
    and restaurant_id = seated.restaurant_id
    and status = 'open'
  order by created_at
  limit 1;
  if bill.id is null then
    raise exception 'This table has no open bill' using errcode = 'P0002';
  end if;
  return jsonb_build_object(
    'bill_id', bill.id,
    'bill_no', bill.bill_no,
    'total_paise', bill.total_paise,
    'restaurant_id', bill.restaurant_id
  );
end;
$function$;

CREATE OR REPLACE FUNCTION app.request_bill(p_qr_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
  bill public.bills%rowtype;
  previous text;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  perform app.customer_table(p_qr_token);

  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token
    and active
  for update;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;

  select * into bill
  from public.bills
  where table_id = seated.id
    and restaurant_id = seated.restaurant_id
    and status = 'open'
  order by created_at
  limit 1;
  if bill.id is null then
    raise exception 'This table has no open bill' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.bill_events as event
    where event.table_id = seated.id
      and event.action = 'bill_requested'
      and event.handled_at is null
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;

  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'request_bill'
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after
  )
  values (
    seated.restaurant_id,
    bill.id,
    seated.id,
    auth.uid(),
    'bill_requested',
    jsonb_build_object('status', seated.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'bill_requested', 'total_paise', bill.total_paise)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'ok', true,
    'name', seated.name,
    'status', 'bill_requested',
    'bill_no', bill.bill_no
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

CREATE OR REPLACE FUNCTION app.table_for_token(p_qr_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  perform app.customer_table(p_qr_token);
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token
    and active;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'name', seated.name,
    'status', seated.status
  );
end;
$function$;

CREATE OR REPLACE FUNCTION app.customer_menu(p_qr_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  items jsonb;
begin
  seated := app.customer_table(p_qr_token);
  select * into restaurant from public.restaurants where id = seated.restaurant_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id,
    'name', item.name,
    'diet', item.diet,
    'categoryName', category.name,
    'variants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', variant.id,
        'name', variant.name,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', variant.id, null, variant.price_paise,
          seated.floor_id
        )
      ) order by variant.sort_order, variant.name), '[]'::jsonb)
      from public.menu_item_variants as variant
      where variant.item_id = item.id
        and variant.restaurant_id = item.restaurant_id
        and variant.active
    ),
    'addons', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', addon.id,
        'name', addon.name,
        'groupName', addon_group.name,
        'minSelect', addon_group.min_select,
        'maxSelect', addon_group.max_select,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', null, addon.id, addon.price_paise,
          seated.floor_id
        )
      ) order by addon_group.name, addon.name), '[]'::jsonb)
      from public.addon_groups as addon_group
      join public.addons as addon on addon.group_id = addon_group.id
      where addon_group.item_id = item.id
        and addon_group.restaurant_id = item.restaurant_id
        and addon_group.active
        and addon.active
    )
  ) order by category.name, item.name), '[]'::jsonb)
  into items
  from public.menu_items as item
  left join public.menu_categories as category on category.id = item.category_id
  where item.restaurant_id = seated.restaurant_id
    and item.active
    and item.available;

  return jsonb_build_object(
    'tableName', seated.name,
    'restaurantName', restaurant.name,
    'primary', case
      when restaurant.brand->>'primary' ~ '^#[0-9A-Fa-f]{6}$'
        then restaurant.brand->>'primary'
      else null
    end,
    'logo', case
      when restaurant.logo_path ~ '^[A-Za-z0-9_./-]+$' then restaurant.logo_path
      else null
    end,
    'razorpay', app.razorpay_enabled(restaurant.id),
    'needsApproval', restaurant.approve_customer_orders,
    'items', items
  );
end;
$function$;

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
  composed jsonb;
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
  composed := app.compose_bill(
    seated.restaurant_id,
    'cashier'::public.staff_role,
    app.snapshot_lines(seated.restaurant_id, 'dine_in', p_lines, seated.floor_id),
    '{}'::uuid[]
  );
  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'customer_order'
  ) then
    return jsonb_build_object('error', 'Too many requests. Wait a moment and try again.');
  end if;

  zone := restaurant.timezone;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(seated.restaurant_id, null, opened_at, null);
  hold := restaurant.approve_customer_orders;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  perform set_config('app.kitchen_hold', case when hold then 'on' else 'off' end, true);
  perform set_config('app.kot_source', 'customer_qr', true);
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

CREATE OR REPLACE FUNCTION app.capture_kot_line()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  station uuid;
  ticket uuid;
  next_no integer;
  origin text;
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
  origin := case
    when new.customer_order_id is not null then 'customer_qr'
    else coalesce(
      nullif(pg_catalog.current_setting('app.kot_source', true), ''),
      'counter'
    )
  end;
  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = new.bill_id
    and kot.station_id = station
    and kot.source = origin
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
    insert into public.kots (restaurant_id, bill_id, station_id, kot_no, source)
    values (new.restaurant_id, new.bill_id, station, next_no, origin)
    returning id into ticket;
  end if;
  insert into public.kot_items (
    restaurant_id, kot_id, bill_line_id, station_id, status
  )
  values (new.restaurant_id, ticket, new.id, station, 'new');
  perform app.post_line_stock(new.id, 'kot');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION app.release_held_lines(p_order_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  held public.bill_lines%rowtype;
  station uuid;
  ticket uuid;
  next_no integer;
  previous text;
  origin text;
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
    origin := case
      when held.customer_order_id is not null then 'customer_qr'
      else coalesce(
        nullif(pg_catalog.current_setting('app.kot_source', true), ''),
        'counter'
      )
    end;
    select kot.id into ticket
    from public.kots as kot
    where kot.bill_id = held.bill_id
      and kot.station_id = station
      and kot.source = origin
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
      insert into public.kots (restaurant_id, bill_id, station_id, kot_no, source)
      values (held.restaurant_id, held.bill_id, station, next_no, origin)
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
$function$;

CREATE OR REPLACE FUNCTION app.captain_send(p_table_id uuid, p_lines jsonb, p_notes text[], p_order_note text, p_terminal_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  open_bill uuid;
  placed jsonb;
  previous text;
  note_index integer;
  line_id uuid;
  fresh_count integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_table_id is null then
    raise exception 'A table is required' using errcode = '23502';
  end if;
  if not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;

  select id into open_bill
  from public.bills
  where restaurant_id = actor.restaurant_id
    and table_id = p_table_id
    and status = 'open'
  order by created_at
  limit 1;

  -- Tickets from the captain's tablet are tagged captain.
  perform set_config('app.kot_source', 'captain', true);
  if open_bill is null then
    placed := app.place_order(
      p_table_id,
      'dine_in'::public.order_type,
      p_lines,
      null,
      p_terminal_id,
      '{}'::uuid[]
    );
    perform set_config('app.kot_source', '', true);
    perform app.set_line_notes((placed->>'id')::uuid, p_notes, p_order_note);
    return placed;
  end if;

  placed := app.add_items(open_bill, p_lines);
  perform set_config('app.kot_source', '', true);
  fresh_count := coalesce(cardinality(p_notes), 0);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if nullif(btrim(coalesce(p_order_note, '')), '') is not null then
    update public.bills
    set note = left(btrim(p_order_note), 200)
    where id = open_bill;
  end if;
  if fresh_count > 0 then
    for note_index in 1 .. fresh_count
    loop
      select id into line_id
      from public.bill_lines
      where bill_id = open_bill
        and kind = 'item'
      order by sort_order desc
      offset fresh_count - note_index
      limit 1;
      if line_id is not null then
        update public.bill_lines
        set note = nullif(left(btrim(coalesce(p_notes[note_index], '')), 120), '')
        where id = line_id;
      end if;
    end loop;
  end if;
  perform app.restore_bill_write(previous);
  return placed;
exception
  when others then
    perform set_config('app.kot_source', '', true);
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

create or replace view public.kot_board
with (security_invoker = true)
as
select
  item.id as item_id,
  item.restaurant_id,
  item.kot_id,
  item.bill_line_id,
  item.station_id,
  item.status,
  item.created_at,
  item.status_at,
  kot.kot_no,
  kot.bill_id,
  kot.created_at as kot_created_at,
  app.derive_kot_status(kot.id) as kot_status,
  app.derive_bill_kitchen_status(kot.bill_id) as bill_kitchen_status,
  kot.source
from public.kot_items as item
join public.kots as kot on kot.id = item.kot_id
where kot.source = 'customer_qr'
  or exists (
    select 1
    from public.restaurants as restaurant
    where restaurant.id = kot.restaurant_id
      and restaurant.kds_show_counter_orders
  );

-- Settings > Kitchen. Owner only.
create or replace function app.save_kitchen_settings(
  p_show_counter_orders boolean,
  p_print_counter_kot boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  actor public.staff%rowtype;
  saved public.restaurants%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_show_counter_orders is null or p_print_counter_kot is null then
    raise exception 'Choose both kitchen settings' using errcode = '23502';
  end if;
  update public.restaurants
  set kds_show_counter_orders = p_show_counter_orders,
      print_counter_kot = p_print_counter_kot
  where id = actor.restaurant_id
  returning * into saved;
  return jsonb_build_object(
    'showCounterOrders', saved.kds_show_counter_orders,
    'printCounterKot', saved.print_counter_kot
  );
end;
$function$;

revoke all on function app.save_kitchen_settings(boolean, boolean) from public, anon;
grant execute on function app.save_kitchen_settings(boolean, boolean) to authenticated;

-- >>> 20261205120000_approval_policy.sql
-- Round 3, prompt 4: manager-PIN gates become an approval policy.
--
-- restaurants.approval_policy holds one switch per action: discount,
-- bill_edit, bill_delete, refund, upi_without_utr, wastage. A missing key is
-- off, and every switch starts off: no approval is needed. When a switch is
-- on, the RPC for that action asks for a manager PIN again, as before.
-- Cashier sign-in PINs and clock-in PINs are untouched.
--
-- Accountability stays: each action records who, when, the amount and a
-- reason. UPI without a UTR is flagged "confirmed without UTR" and needs a
-- reason; a discount writes a 'discounted' bill event when the bill settles.
-- app.exception_summary reports the count and value per staff member.

-- 1. The policy -------------------------------------------------------------

create or replace function app.approval_policy_valid(p_policy jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select pg_catalog.jsonb_typeof(p_policy) = 'object'
    and not exists (
      select 1
      from pg_catalog.jsonb_each(p_policy) as entry
      where entry.key not in (
          'discount', 'bill_edit', 'bill_delete', 'refund', 'upi_without_utr', 'wastage'
        )
        or pg_catalog.jsonb_typeof(entry.value) <> 'boolean'
    );
$$;

alter table public.restaurants
  add column approval_policy jsonb not null default '{}'::jsonb;
alter table public.restaurants
  add constraint restaurants_approval_policy_chk
  check (app.approval_policy_valid(approval_policy));

comment on column public.restaurants.approval_policy is
  'Which actions need a manager PIN: discount, bill_edit, bill_delete, refund, upi_without_utr, wastage. Missing or false: no approval.';
comment on column public.restaurants.require_upi_confirmation is
  'Superseded by approval_policy.upi_without_utr; no longer read.';

create or replace function app.approval_required(p_restaurant_id uuid, p_action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select (restaurant.approval_policy ->> p_action)::boolean
      from public.restaurants as restaurant
      where restaurant.id = p_restaurant_id
    ),
    false
  );
$$;

-- Returns who approved: the caller when no approval is needed, otherwise the
-- manager whose PIN was given. Raises when a needed PIN is missing or wrong.
create or replace function app.require_approval(p_restaurant_id uuid, p_action text, p_pin text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  approver uuid;
begin
  if not app.approval_required(p_restaurant_id, p_action) then
    return (select auth.uid());
  end if;
  approver := app.manager_approver(p_pin);
  if approver is null then
    raise exception 'A manager PIN is required' using errcode = '42501';
  end if;
  return approver;
end;
$$;

create or replace function app.bill_action_policy(p_action text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_action
    when 'edit' then 'bill_edit'
    when 'void' then 'bill_delete'
    when 'return' then 'refund'
  end;
$$;

-- approval_policy_valid stays executable: the table's check constraint calls it.
revoke all on function app.approval_required(uuid, text) from public, authenticated;
revoke all on function app.require_approval(uuid, text, text) from public, authenticated;
revoke all on function app.bill_action_policy(text) from public, authenticated;

alter table public.settings_events drop constraint settings_events_action_check;