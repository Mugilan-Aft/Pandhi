CREATE OR REPLACE FUNCTION app.settle_if_covered(p_bill_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting integer;
  previous text;
  opened_shift uuid;
  channel_note text;
begin
  select * into bill from public.bills where id = p_bill_id for update;
  if bill.id is null or bill.status = 'settled' then
    return bill.status = 'settled';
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
  opened_shift := app.open_shift_id(bill.id);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set
    status = 'settled',
    settled_by = coalesce((select auth.uid()), bill.created_by),
    shift_id = opened_shift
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
    jsonb_build_object(
      'status', 'settled',
      'total_paise', bill.total_paise,
      'paid_paise', captured,
      'shift_id', opened_shift,
      'channels', coalesce(
        (
          select jsonb_agg(
            jsonb_build_object(
              'method', payment.method,
              'channel_id', payment.channel_id,
              'source', payment.source,
              'amount_paise', payment.amount_paise
            )
            order by payment.created_at
          )
          from public.payments as payment
          where payment.bill_id = bill.id
        ),
        '[]'::jsonb
      )
    )
  );
  -- A discount is never silent: who settled it, the amount and the rules.
  if bill.discount_paise > 0 then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, after, reason
    )
    values (
      bill.restaurant_id,
      bill.id,
      coalesce((select auth.uid()), bill.created_by),
      'discounted',
      jsonb_build_object(
        'discount_paise', bill.discount_paise,
        'total_paise', bill.total_paise,
        'rule_ids', to_jsonb(coalesce(bill.discount_rule_ids, '{}'::uuid[]))
      ),
      coalesce(
        (
          select string_agg(rule.name, ', ' order by rule.name)
          from public.discount_rules as rule
          where rule.id = any (bill.discount_rule_ids)
        ),
        'Discount'
      )
    );
  end if;
  perform app.post_bill_stock(bill.id);
  perform app.apply_customer_settlement(bill.id);
  select string_agg(labelled.channel_label, ', ' order by labelled.channel_label)
  into channel_note
  from (
    select distinct coalesce(channel.label, payment.method::text) as channel_label
    from public.payments as payment
    left join public.payment_channels as channel on channel.id = payment.channel_id
    where payment.bill_id = bill.id
  ) as labelled;
  update public.loyalty_ledger
  set reason = left(reason || ' via ' || coalesce(channel_note, 'none'), 200)
  where bill_id = bill.id
    and kind in ('earn', 'redeem')
    and reason not like '% via %';
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;


-- 6. Wastage ---------------------------------------------------------------------
alter table public.stock_wastage drop constraint stock_wastage_reason_chk;
alter table public.stock_wastage add constraint stock_wastage_reason_chk
  check (reason = any (array['spoilage'::text, 'spillage'::text, 'expired'::text, 'staff_meal'::text, 'other'::text]));
alter table public.wastage_requests drop constraint wastage_requests_reason_chk;
alter table public.wastage_requests add constraint wastage_requests_reason_chk
  check (reason = any (array['spoilage'::text, 'spillage'::text, 'expired'::text, 'staff_meal'::text, 'other'::text]));

CREATE OR REPLACE FUNCTION app.record_wastage(p_item_id uuid, p_qty text, p_reason text, p_note text, p_photo_path text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  if p_reason is null or p_reason not in ('spoilage', 'spillage', 'expired', 'staff_meal', 'other') then
    raise exception 'That wastage reason is not recognised' using errcode = '22023';
  end if;
  if p_reason = 'other' and clean_note = '' then
    raise exception 'Say what happened in the note' using errcode = '23514';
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
  if app.approval_required(actor.restaurant_id, 'wastage')
    and cost > threshold
    and actor.role <> 'owner'::public.staff_role
  then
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
$function$;

CREATE OR REPLACE FUNCTION app.approve_wastage(p_request_id uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  request public.wastage_requests%rowtype;
  item public.inventory_items%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if actor.role = 'manager'::public.staff_role
    and app.approval_required(actor.restaurant_id, 'wastage')
    and app.manager_approver(p_pin) is null
  then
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
$function$;


-- 7. Exceptions: per staff member, the count and value of each action -----------
create or replace function app.exception_summary(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  zone text;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 366 then
    raise exception 'Choose a date range of at most a year' using errcode = '23514';
  end if;
  select restaurant.timezone into zone
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;

  with events as (
    select
      event.actor_id as staff_id,
      event.action,
      event.bill_id,
      coalesce((event.before ->> 'total_paise')::bigint, 0) as amount
    from public.bill_events as event
    where event.restaurant_id = actor.restaurant_id
      and event.action in ('voided', 'returned', 'reissued')
      and (event.at at time zone zone)::date between p_from and p_to
  ),
  facts as (
    select coalesce(bill.settled_by, bill.created_by) as staff_id, 'discount' as kind, bill.discount_paise as amount
    from public.bills as bill
    where bill.restaurant_id = actor.restaurant_id
      and bill.status = 'settled'
      and bill.discount_paise > 0
      and bill.business_date between p_from and p_to
    union all
    select staff_id, 'edit', amount from events where action = 'reissued'
    union all
    select voided.staff_id, 'delete', voided.amount
    from events as voided
    where voided.action = 'voided'
      and not exists (
        select 1 from events as edited
        where edited.bill_id = voided.bill_id and edited.action = 'reissued'
      )
    union all
    select staff_id, 'return', amount from events where action = 'returned'
    union all
    select refund.created_by, 'refund', refund.amount_paise
    from public.payment_refunds as refund
    where refund.restaurant_id = actor.restaurant_id
      and (refund.created_at at time zone zone)::date between p_from and p_to
    union all
    select wastage.created_by, 'wastage', wastage.cost_paise
    from public.stock_wastage as wastage
    where wastage.restaurant_id = actor.restaurant_id
      and (wastage.created_at at time zone zone)::date between p_from and p_to
    union all
    -- Counted for whoever took the payment, even when a manager's PIN approved it.
    select event.actor_id, 'upi_no_utr', coalesce((event.after ->> 'amount_paise')::bigint, 0)
    from public.bill_events as event
    where event.restaurant_id = actor.restaurant_id
      and event.action = 'upi_confirmed_without_utr'
      and (event.at at time zone zone)::date between p_from and p_to
  ),
  per_staff as (
    select
      facts.staff_id,
      count(*) filter (where kind = 'discount') as discount_count,
      coalesce(sum(amount) filter (where kind = 'discount'), 0) as discount_paise,
      count(*) filter (where kind = 'edit') as edit_count,
      coalesce(sum(amount) filter (where kind = 'edit'), 0) as edit_paise,
      count(*) filter (where kind = 'delete') as delete_count,
      coalesce(sum(amount) filter (where kind = 'delete'), 0) as delete_paise,
      count(*) filter (where kind = 'return') as return_count,
      coalesce(sum(amount) filter (where kind = 'return'), 0) as return_paise,
      count(*) filter (where kind = 'refund') as refund_count,
      coalesce(sum(amount) filter (where kind = 'refund'), 0) as refund_paise,
      count(*) filter (where kind = 'wastage') as wastage_count,
      coalesce(sum(amount) filter (where kind = 'wastage'), 0) as wastage_paise,
      count(*) filter (where kind = 'upi_no_utr') as upi_no_utr_count,
      coalesce(sum(amount) filter (where kind = 'upi_no_utr'), 0) as upi_no_utr_paise
    from facts
    group by facts.staff_id
  )
  select jsonb_build_object(
    'from', p_from,
    'to', p_to,
    'rows', coalesce(
      jsonb_agg(
        jsonb_build_object(
          'staffId', per_staff.staff_id,
          'name', coalesce(member.display_name, 'Unknown staff'),
          'role', member.role,
          'discountCount', per_staff.discount_count,
          'discountPaise', per_staff.discount_paise,
          'editCount', per_staff.edit_count,
          'editPaise', per_staff.edit_paise,
          'deleteCount', per_staff.delete_count,
          'deletePaise', per_staff.delete_paise,
          'returnCount', per_staff.return_count,
          'returnPaise', per_staff.return_paise,
          'refundCount', per_staff.refund_count,
          'refundPaise', per_staff.refund_paise,
          'wastageCount', per_staff.wastage_count,
          'wastagePaise', per_staff.wastage_paise,
          'upiNoUtrCount', per_staff.upi_no_utr_count,
          'upiNoUtrPaise', per_staff.upi_no_utr_paise
        )
        order by coalesce(member.display_name, 'Unknown staff')
      ),
      '[]'::jsonb
    )
  )
  into result
  from per_staff
  left join public.staff as member
    on member.user_id = per_staff.staff_id
   and member.restaurant_id = actor.restaurant_id;
  return result;
end;
$$;

revoke all on function app.exception_summary(date, date) from public;
grant execute on function app.exception_summary(date, date) to authenticated;

-- >>> 20261206120000_qr_menu_card.sql
-- Guest menu: the same Menu-tab rows, including a photo and items that are
-- marked unavailable (the page greys those out). Inactive items stay hidden.
-- The order view also returns the bill number the guest is shown.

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
    'available', item.available,
    'imagePath', case
      when item.image_path ~ '^[A-Za-z0-9_./-]+$' then item.image_path
      else null
    end,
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
    and item.active;

  return jsonb_build_object(
    'tableName', seated.name,
    'floorName', (
      select room.name from public.floors as room where room.id = seated.floor_id
    ),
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
  where line.customer_order_id = p_order.id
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

-- >>> 20261206140000_customer_order_appends_bill.sql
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

-- >>> 20261206160000_receipt_cols.sql
-- Characters per line on the thermal bill (ruler calibration in Settings >
-- Printer). Default 48 for an 80 mm Font A roll; 32 for a narrow/58 mm roll.

alter table public.restaurants
  add column if not exists receipt_cols integer not null default 48
    constraint restaurants_receipt_cols_chk check (receipt_cols between 24 and 64);

comment on column public.restaurants.receipt_cols is
  'Monospace characters per line on the printed bill. Staff set this from the Printer test ruler.';

create or replace function app.save_receipt_cols(p_cols integer)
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
  if p_cols is null or p_cols < 24 or p_cols > 64 then
    raise exception 'Enter characters per line between 24 and 64'
      using errcode = '23514';
  end if;
  update public.restaurants
  set receipt_cols = p_cols
  where id = actor.restaurant_id
  returning * into saved;
  return jsonb_build_object('receiptCols', saved.receipt_cols);
end;
$function$;

revoke all on function app.save_receipt_cols(integer) from public, anon;
grant execute on function app.save_receipt_cols(integer) to authenticated;

-- >>> 20261206170000_kot_printed_at.sql
-- Arrival KOT print bookkeeping: once a customer_qr ticket is printed on the
-- till, settlement must not print it again. "Order more" must open a fresh
-- ticket for new lines (reuse only unprinted open tickets).

alter table public.kots
  add column if not exists printed_at timestamptz;

comment on column public.kots.printed_at is
  'When the till successfully printed this ticket. Null means not yet printed (or print failed).';

create index if not exists kots_unprinted_qr_idx
  on public.kots (restaurant_id, created_at)
  where source = 'customer_qr' and printed_at is null;