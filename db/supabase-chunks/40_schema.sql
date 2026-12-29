CREATE OR REPLACE FUNCTION app.settle_bill(
  p_bill_id uuid,
  p_payments jsonb,
  p_manager_pin text default null
)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  channel public.payment_channels%rowtype;
  method text;
  amount bigint;
  paid bigint := 0;
  utr text;
  pin text;
  no_utr boolean;
  no_utr_reason text;
  reference text;
  approver uuid;
  next_status public.payment_status;
  confirmed uuid;
  chosen_channel uuid;
  previous text;
  settled boolean;
  print_state jsonb;
  change_approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  if exists (
    select 1 from public.payments where bill_id = bill.id
  ) then
    raise exception 'This bill already has payments' using errcode = '42501';
  end if;
  if p_payments is null or jsonb_typeof(p_payments) <> 'array' or jsonb_array_length(p_payments) = 0 then
    raise exception 'At least one payment is required' using errcode = '23514';
  end if;

  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    if method not in ('cash', 'card', 'upi', 'wallet', 'loyalty', 'other') then
      raise exception 'Payment method is not recognised' using errcode = '22023';
    end if;
    if coalesce(payment->>'amount_paise', '') !~ '^[1-9][0-9]*$' then
      raise exception 'Payment amount must be a positive number of paise' using errcode = '23514';
    end if;
    paid := paid + (payment->>'amount_paise')::bigint;
    if method = 'upi' then
      utr := nullif(payment->>'utr_last4', '');
      if utr is not null and utr !~ '^[0-9]{4}$' then
        raise exception 'Enter the last 4 digits of the UTR' using errcode = '23514';
      end if;
      if nullif(payment->>'channel_id', '') is not null then
        select * into channel
        from public.payment_channels
        where id = (payment->>'channel_id')::uuid
          and restaurant_id = actor.restaurant_id
          and enabled;
        if not found then
          raise exception 'Payment channel was not found' using errcode = 'P0002';
        end if;
        if channel.type = 'phonepe_static' then
          raise exception 'NOT_CONFIGURED' using errcode = '0A000';
        end if;
        if channel.type = 'razorpay' then
          raise exception 'Razorpay is confirmed by the payment provider' using errcode = '42501';
        end if;
      end if;
    end if;
  end loop;
  if paid <> bill.total_paise then
    raise exception 'Payments must equal the bill total' using errcode = '23514';
  end if;

  -- The guest holds paper with another total: print again, and a manager
  -- approves. A failed print counts as tried, so the printer never blocks.
  print_state := app.bill_print_checks(bill);
  if bill.printed_total_paise is not null and (print_state->>'needs_print')::boolean then
    raise exception 'The bill changed after it was printed. Print it again.'
      using errcode = '42501';
  end if;
  if (print_state->>'needs_approval')::boolean then
    change_approver := app.require_approval(
      actor.restaurant_id, 'edit_after_print', p_manager_pin
    );
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if change_approver is not null then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after
    )
    values (
      actor.restaurant_id,
      bill.id,
      change_approver,
      'print_change_approved',
      jsonb_build_object('printed_total_paise', bill.printed_total_paise),
      jsonb_build_object('total_paise', bill.total_paise, 'settled_by', actor.user_id)
    );
  end if;
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    pin := nullif(payment->>'manager_pin', '');
    approver := null;
    confirmed := null;
    no_utr := false;
    next_status := 'captured';
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' then
      if utr is not null then
        confirmed := actor.user_id;
      elsif app.approval_required(actor.restaurant_id, 'upi_without_utr') and pin is null then
        -- The policy asks for a PIN and none was given: wait for confirmation.
        next_status := 'pending';
      else
        if app.approval_required(actor.restaurant_id, 'upi_without_utr') then
          approver := app.manager_approver(pin);
          if approver is null then
            perform app.restore_bill_write(previous);
            raise exception 'Manager PIN was not accepted' using errcode = '42501';
          end if;
          confirmed := approver;
        else
          confirmed := actor.user_id;
        end if;
        no_utr := true;
        no_utr_reason := btrim(coalesce(payment->>'no_utr_reason', ''));
        if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
          perform app.restore_bill_write(previous);
          raise exception 'Choose why there is no UTR' using errcode = '23514';
        end if;
        perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
      end if;
    else
      confirmed := actor.user_id;
    end if;
    insert into public.payments (
      restaurant_id,
      bill_id,
      amount_paise,
      method,
      reference,
      status,
      channel_id,
      utr_last4,
      confirmed_by,
      confirmed_at,
      confirmed_without_utr
    )
    values (
      actor.restaurant_id,
      bill.id,
      amount,
      method::public.payment_method,
      reference,
      next_status,
      chosen_channel,
      case when next_status = 'captured' then utr else null end,
      case when next_status = 'captured' then confirmed else null end,
      case when next_status = 'captured' then pg_catalog.now() else null end,
      next_status = 'captured' and no_utr
    );
  end loop;
  perform app.restore_bill_write(previous);
  settled := app.settle_if_covered(bill.id);
  select status into bill.status from public.bills where id = bill.id;
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', bill.status,
    'total_paise', bill.total_paise,
    'settled', settled,
    'payments', app.payment_rows(bill.id)
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

revoke all on function app.settle_bill(uuid, jsonb, text) from public, anon;
grant execute on function app.settle_bill(uuid, jsonb, text) to authenticated;

-- >>> 20261209120000_confirm_own_pin.sql
-- The owner's screens ask for the owner's PIN again after some idle time.
-- This checks the caller's own PIN, with the same limit of 5 wrong PINs in
-- 10 minutes as the other PIN checks. It returns its answer instead of
-- raising, so wrong PINs are really counted.

create function app.confirm_own_pin(p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  failures integer;
  matched boolean;
begin
  select * into actor
  from public.staff
  where user_id = (select auth.uid())
    and active;
  if actor.id is null then
    return jsonb_build_object('status', 'denied');
  end if;
  if actor.pin_hash is null then
    return jsonb_build_object('status', 'no_pin');
  end if;
  select count(*) into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = actor.restaurant_id
    and attempt.caller_user_id = actor.user_id
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';
  if failures >= 5 then
    return jsonb_build_object('status', 'limited');
  end if;
  matched := coalesce(
    p_pin ~ '^[0-9]{4,6}$'
      and actor.pin_hash = extensions.crypt(p_pin, actor.pin_hash),
    false
  );
  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (actor.restaurant_id, actor.user_id, matched);
  return jsonb_build_object('status', case when matched then 'ok' else 'denied' end);
end;
$$;

revoke all on function app.confirm_own_pin(text) from public, anon;
grant execute on function app.confirm_own_pin(text) to authenticated;

-- >>> 20261210100000_non_ac_tables.sql
-- Tables in Non-AC rooms.
--
-- floors.service_mode keeps its two values: 'table' is an AC room and
-- 'counter' is a Non-AC room. Until now a Non-AC room could have no tables.
-- Now both can. Dine-in in an AC room still needs a table; in a Non-AC room
-- the table is optional.
--
-- A bill records its room and its area (AC or Non-AC). One trigger takes them
-- from the table, whichever function makes or moves the bill.

drop trigger if exists dining_tables_room_guard on public.dining_tables;
drop trigger if exists floors_room_mode_guard on public.floors;
drop function if exists app.guard_table_room();
drop function if exists app.guard_room_mode();

create function app.set_bill_room()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  room public.floors%rowtype;
begin
  -- An edited or returned bill is the same meal: it keeps the first bill's room.
  if tg_op = 'INSERT'
    and coalesce(new.replaces_bill_id, new.credits_bill_id) is not null
  then
    select first_bill.floor_id, first_bill.service_area
    into new.floor_id, new.service_area
    from public.bills as first_bill
    where first_bill.id = coalesce(new.replaces_bill_id, new.credits_bill_id);
    return new;
  end if;
  if new.order_type = 'dine_in' and new.table_id is not null then
    select floor.* into room
    from public.dining_tables as tbl
    join public.floors as floor on floor.id = tbl.floor_id
    where tbl.id = new.table_id;
    if room.id is not null then
      new.floor_id := room.id;
      new.service_area := case
        when room.service_mode = 'counter' then 'non_ac' else 'ac'
      end;
    end if;
  end if;
  return new;
end;
$$;

revoke all on function app.set_bill_room() from public, anon, authenticated;

create trigger bills_set_room
before insert on public.bills
for each row execute function app.set_bill_room();

create trigger bills_set_room_on_move
before update of table_id on public.bills
for each row
when (old.status = 'open' and new.table_id is distinct from old.table_id)
execute function app.set_bill_room();

-- Bills that are open now and were opened on the floor map have no room yet.
-- Paid bills are not touched.
do $$
begin
  perform pg_catalog.set_config('app.bill_write', 'on', true);
  update public.bills as bill
  set
    floor_id = tbl.floor_id,
    service_area = case when room.service_mode = 'counter' then 'non_ac' else 'ac' end
  from public.dining_tables as tbl
  join public.floors as room on room.id = tbl.floor_id
  where bill.table_id = tbl.id
    and bill.status = 'open'
    and bill.order_type = 'dine_in'
    and (bill.floor_id is null or bill.service_area is null);
  perform pg_catalog.set_config('app.bill_write', 'off', true);
end;
$$;

-- As before, but a table is welcome in a Non-AC room.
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
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids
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

-- The bill list says which Non-AC table it was.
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
            when bill.service_area = 'non_ac' then concat_ws(': ', 'Non-AC', tbl.name)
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

-- >>> 20261210110000_qr_in_every_room.sql
-- The QR menu works at every active table, in AC and Non-AC rooms.
--
-- app.customer_table is the one gate for the guest's menu, order, order
-- status, call staff, bill request and feedback. It refused tables outside an
-- AC room. Now it refuses only unknown links and inactive tables, with the
-- same words, so a guess learns nothing. Prices come from the table's room.

create or replace function app.customer_table(p_qr_token text)
returns public.dining_tables
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token
    and active;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return seated;
end;
$$;

-- >>> 20261210120000_room_prices_everywhere.sql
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
) from public, anon;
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