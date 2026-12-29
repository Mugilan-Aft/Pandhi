-- A later QR order on a table that already has an open bill is added to
-- that bill. Totals are recomposed in Postgres. A settled bill is left
-- alone and the next order opens a new one.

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

CREATE OR REPLACE FUNCTION app.customer_order_view(p_order public.customer_orders)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  bill public.bills%rowtype;
  kitchen text;
  lines jsonb;
begin
  select * into bill from public.bills where id = p_order.bill_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', line.item_name,
    'variant', line.variant_name,
    'qty', line.qty,
    'lineTotalPaise', line.line_total_paise
  ) order by line.sort_order), '[]'::jsonb)
  into lines
  from public.bill_lines as line
  where line.bill_id = bill.id
    and line.kind = 'item';
  kitchen := app.derive_bill_kitchen_status(bill.id)::text;
  return jsonb_build_object(
    'orderRef', p_order.order_ref,
    'billNo', bill.bill_no,
    'state', case
      when bill.status = 'settled' then 'settled'
      when p_order.status = 'waiting' then 'waiting'
      when kitchen is null then 'received'
      else kitchen
    end,
    'totalPaise', bill.total_paise,
    'lines', lines,
    'canRate', bill.status = 'settled' and not exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    ),
    'rated', exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    )
  );
end;
$function$;
