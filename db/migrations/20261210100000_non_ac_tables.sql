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

revoke all on function app.set_bill_room() from public, anonymous, authenticated;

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
