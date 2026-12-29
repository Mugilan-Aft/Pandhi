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

-- Reuse an open ticket only while it has not been printed. After arrival
-- print, the next QR append creates a new kot with only the new lines.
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
    and kot.printed_at is null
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
      and kot.printed_at is null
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

-- Staff marks a ticket printed only after the till job succeeds.
CREATE OR REPLACE FUNCTION app.mark_kot_printed(p_kot_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  ticket public.kots%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  );
  select * into ticket
  from public.kots
  where id = p_kot_id
    and restaurant_id = actor.restaurant_id
  for update;
  if ticket.id is null then
    return jsonb_build_object('error', 'Kitchen ticket was not found.');
  end if;
  if ticket.printed_at is not null then
    return jsonb_build_object('ok', true, 'printed_at', ticket.printed_at);
  end if;
  update public.kots
  set printed_at = clock_timestamp(),
      updated_at = clock_timestamp()
  where id = ticket.id
  returning * into ticket;
  return jsonb_build_object('ok', true, 'printed_at', ticket.printed_at);
end;
$function$;

revoke all on function app.mark_kot_printed(uuid) from public;
grant execute on function app.mark_kot_printed(uuid) to authenticated;

-- Guest order view: bill request state for the QR menu confirmation sheet.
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
  bill_requested boolean;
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
  bill_requested := exists (
    select 1
    from public.bill_events as event
    where event.bill_id = bill.id
      and event.action = 'bill_requested'
      and event.handled_at is null
  );
  return jsonb_build_object(
    'orderRef', p_order.order_ref,
    'billNo', bill.bill_no,
    'state', case
      when bill.status = 'settled' then 'settled'
      when p_order.status = 'waiting' then 'waiting'
      when kitchen is null then 'received'
      else kitchen
    end,
    'billRequested', bill_requested,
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
