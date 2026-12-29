-- Edit bill items before payment (docs/bill-edit-before-payment.md).
--
-- A printed bill that is not paid yet is voided and a new bill is issued with
-- the corrected items, in one transaction. The kitchen gets only what
-- changed: an "added" ticket for new or increased items, a "cancel" ticket
-- for removed or decreased ones.
--
-- Additive: two columns on kitchen tickets, one on requests, new functions.
-- request_bill_action gains an optional p_proposed; the old signature is
-- replaced so 4-argument calls from older tills keep working.

alter table public.kots
  add column kind text not null default 'order'
    check (kind in ('order', 'added', 'cancel'));

comment on column public.kots.kind is
  'order: the usual ticket. added and cancel: what changed when a bill was edited before payment.';

alter table public.kot_items
  add column qty integer check (qty is null or qty > 0);

comment on column public.kot_items.qty is
  'How many of the line this ticket is for. Null: the whole line.';

alter table public.bill_action_requests
  add column proposed jsonb
    check (proposed is null or jsonb_typeof(proposed) = 'object');

comment on column public.bill_action_requests.proposed is
  'An edit before payment: the corrected lines, discount_ids, notes and order_note.';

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
  -- An edited or reissued bill: the kitchen already has it, or gets only
  -- the difference (app.edit_open_bill). Its stock still moves.
  if coalesce(pg_catalog.current_setting('app.kot_capture', true), '') = 'off' then
    perform app.post_line_stock(new.id, 'kot');
    return new;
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

CREATE OR REPLACE FUNCTION app.perform_bill_action(p_bill_id uuid, p_action text, p_reason_code text, p_reason text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  previous text;
  fresh_no text;
  fresh_id uuid;
  notices jsonb := '[]'::jsonb;
  event_action text;
begin
  if p_action not in ('void', 'return', 'edit') then
    raise exception 'That bill action is not recognised' using errcode = '22023';
  end if;
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.require_bill_authority(p_pin, p_action);
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if p_action = 'return' and bill.status <> 'settled' then
    raise exception 'Only a settled bill can be returned' using errcode = '42501';
  end if;
  if p_action in ('void', 'edit') and bill.status not in ('open', 'settled') then
    raise exception 'This bill cannot be voided' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if p_action = 'return' then
    fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
      subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
      business_date, created_by, credits_bill_id
    )
    values (
      bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
      'returned', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
      bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id, bill.id
    )
    returning id into fresh_id;
    event_action := 'returned';
  else
    update public.bills
    set status = 'void'
    where id = bill.id;
    event_action := 'voided';
    if p_action = 'edit' then
      fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
      insert into public.bills (
        restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
        subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
        business_date, created_by, replaces_bill_id, discount_rule_ids, note
      )
      values (
        bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
        'open', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
        bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id,
        bill.id, bill.discount_rule_ids, bill.note
      )
      returning id into fresh_id;
      -- A settled bill's food was served: its copy makes no tickets.
      perform pg_catalog.set_config('app.kot_capture', 'off', true);
      insert into public.bill_lines (
        restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
        item_name, variant_name, addon_snapshot, qty, unit_price_paise, tax_rate_bp,
        tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order, note
      )
      select
        line.restaurant_id, fresh_id, line.kind, line.menu_item_id, line.variant_id,
        line.category_id, line.item_name, line.variant_name, line.addon_snapshot, line.qty,
        line.unit_price_paise, line.tax_rate_bp, line.tax_inclusive, line.line_discount_paise,
        line.tax_paise, line.line_total_paise, line.sort_order, line.note
      from public.bill_lines as line
      where line.bill_id = bill.id;
      perform pg_catalog.set_config('app.kot_capture', '', true);
      event_action := 'reissued';
    end if;
  end if;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', case when p_action = 'return' then bill.status else 'void' end,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'linked_bill_id', fresh_id,
      'linked_bill_no', fresh_no
    ),
    reason
  );
  if p_action = 'edit' then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id,
      bill.id,
      actor.user_id,
      'reissued',
      jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
      jsonb_build_object(
        'status', 'open',
        'total_paise', bill.total_paise,
        'reason_code', code,
        'linked_bill_id', fresh_id,
        'linked_bill_no', fresh_no
      ),
      reason
    );
  end if;
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    case p_action
      when 'return' then 'Bill returned'
      when 'edit' then 'Bill voided and reissued'
      else 'Bill voided'
    end,
    bill.bill_no || ' ' || code::text || '. ' || reason,
    bill.total_paise
  );
  perform app.reverse_bill_stock(
    bill.id,
    case when p_action = 'return' then 'return' else 'void' end
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', case when p_action = 'return' then bill.status else 'void' end,
    'total_paise', bill.total_paise,
    'linked_bill_id', fresh_id,
    'linked_bill_no', fresh_no,
    'notifications', notices
  );
exception
  when others then
    perform pg_catalog.set_config('app.kot_capture', '', true);
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

-- The kitchen's name for a dish: item size, add-ons and note.
create function app.dish_key(p_variant_id uuid, p_addons jsonb, p_note text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_variant_id::text, '')
    || '|' || coalesce(p_addons, '[]'::jsonb)::text
    || '|' || coalesce(btrim(p_note), '');
$$;

revoke all on function app.dish_key(uuid, jsonb, text) from public, anonymous, authenticated;

-- What the kitchen already has for a bill: every dish printed on a KOT of
-- this bill or of the bills it replaced, less what was printed as cancelled.
-- One row per dish (item, size, add-ons, note), with a line to point at.
create function app.kitchen_has(p_bill_id uuid)
returns table (
  dish text,
  qty bigint,
  line_id uuid,
  station_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  with recursive chain (id, depth) as (
    select p_bill_id, 0
    union all
    select bill.replaces_bill_id, chain.depth + 1
    from chain
    join public.bills as bill on bill.id = chain.id
    where bill.replaces_bill_id is not null
      and chain.depth < 50
  ),
  printed as (
    select
      app.dish_key(line.variant_id, line.addon_snapshot, line.note) as dish,
      case when kot.kind = 'cancel' then -1 else 1 end
        * coalesce(item.qty, line.qty) as qty,
      line.id as line_id,
      item.station_id,
      chain.depth,
      line.sort_order
    from chain
    join public.kots as kot on kot.bill_id = chain.id
    join public.kot_items as item on item.kot_id = kot.id
    join public.bill_lines as line on line.id = item.bill_line_id
    where kot.printed_at is not null
  )
  select
    printed.dish,
    sum(printed.qty)::bigint,
    (array_agg(printed.line_id order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.station_id order by printed.depth, printed.sort_order))[1]
  from printed
  group by printed.dish
  having sum(printed.qty) > 0;
$$;

revoke all on function app.kitchen_has(uuid) from public, anonymous, authenticated;

-- A ticket of this kind for this bill and station, made once per edit.
create function app.edit_ticket(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_station_id uuid,
  p_kind text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  ticket uuid;
  next_no integer;
begin
  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = p_bill_id
    and kot.station_id = p_station_id
    and kot.kind = p_kind
    and kot.printed_at is null;
  if ticket is not null then
    return ticket;
  end if;
  select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
  from public.kots as kot
  where kot.restaurant_id = p_restaurant_id;
  insert into public.kots (restaurant_id, bill_id, station_id, kot_no, source, kind)
  values (p_restaurant_id, p_bill_id, p_station_id, next_no, 'counter', p_kind)
  returning id into ticket;
  return ticket;
end;
$$;

revoke all on function app.edit_ticket(uuid, uuid, uuid, text) from public, anonymous, authenticated;

-- An open bill that is not paid yet, corrected: the old bill is voided and
-- a new one is issued with these lines, in one transaction. The kitchen gets
-- only what changed. Owner or manager; a cashier asks (request_bill_action).
create function app.edit_open_bill(
  p_bill_id uuid,
  p_lines jsonb,
  p_discount_ids uuid[],
  p_notes text[],
  p_order_note text,
  p_reason_code text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  old public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  previous text;
  discounts uuid[] := coalesce(p_discount_ids, '{}'::uuid[]);
  composed jsonb;
  line jsonb;
  zone text;
  opened_at timestamptz := pg_catalog.now();
  fresh_id uuid;
  fresh_no text;
  fresh_total bigint;
  had jsonb;
  want record;
  gone record;
  remaining bigint;
  covered bigint;
  ticket uuid;
  notices jsonb;
begin
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if actor.role = 'cashier' then
    raise exception 'A cashier asks a manager to edit a bill' using errcode = '42501';
  end if;
  if p_lines is null
    or pg_catalog.jsonb_typeof(p_lines) <> 'array'
    or pg_catalog.jsonb_array_length(p_lines) = 0
  then
    raise exception 'Add at least one item' using errcode = '23514';
  end if;
  select * into old
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if old.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if old.status <> 'open' then
    raise exception 'Only an open bill can be edited before payment' using errcode = '42501';
  end if;
  if exists (select 1 from public.payments where bill_id = old.id) then
    raise exception 'This bill already has a payment, so it cannot be edited' using errcode = '42501';
  end if;
  if old.order_type not in ('takeaway', 'dine_in') then
    raise exception 'Only a counter or table bill can be edited here' using errcode = '42501';
  end if;
  if old.customer_id is not null then
    discounts := app.membership_discount_ids(actor.restaurant_id, old.customer_id, discounts);
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  -- 1. The printed bill is voided. Its stock comes back once.
  update public.bills
  set status = 'void'
  where id = old.id;
  perform app.reverse_bill_stock(old.id, 'void');

  -- 2. The new bill, priced like a new order in the same room.
  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, old.order_type, p_lines, old.floor_id),
    discounts
  );
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  fresh_no := app.allocate_bill_no(actor.restaurant_id, old.terminal_id, opened_at);
  insert into public.bills (
    restaurant_id, bill_no, fy, order_type, table_id, floor_id, service_area,
    customer_id, status, subtotal_paise, discount_paise, tax_breakup,
    round_off_paise, total_paise, terminal_id, business_date, discount_rule_ids,
    created_by, replaces_bill_id
  )
  values (
    actor.restaurant_id,
    fresh_no,
    app.financial_year(opened_at, zone),
    old.order_type,
    old.table_id,
    old.floor_id,
    old.service_area,
    old.customer_id,
    'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    old.terminal_id,
    (opened_at at time zone zone)::date,
    discounts,
    actor.user_id,
    old.id
  )
  returning id, total_paise into fresh_id, fresh_total;
  -- The lines post their stock, but make no ordinary tickets: see 3.
  perform pg_catalog.set_config('app.kot_capture', 'off', true);
  for line in select value from pg_catalog.jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(actor.restaurant_id, fresh_id, line);
  end loop;
  perform pg_catalog.set_config('app.kot_capture', '', true);
  perform app.set_line_notes(fresh_id, p_notes, p_order_note);
  perform app.with_bill_write('on');

  -- 3. The kitchen gets what changed: added or more, and what is no more.
  select coalesce(pg_catalog.jsonb_object_agg(has.dish, has.qty), '{}'::jsonb)
  into had
  from app.kitchen_has(old.id) as has;
  for want in
    select
      fresh.id,
      fresh.qty::bigint as qty,
      item.station_id,
      app.dish_key(fresh.variant_id, fresh.addon_snapshot, fresh.note) as dish
    from public.bill_lines as fresh
    join public.menu_items as item on item.id = fresh.menu_item_id
    where fresh.bill_id = fresh_id
      and fresh.kind = 'item'
      and not coalesce(fresh.kitchen_hold, false)
      and item.station_id is not null
    order by fresh.sort_order
  loop
    remaining := coalesce((had->>want.dish)::bigint, 0);
    covered := least(remaining, want.qty);
    had := had || pg_catalog.jsonb_build_object(want.dish, remaining - covered);
    if want.qty > covered then
      ticket := app.edit_ticket(actor.restaurant_id, fresh_id, want.station_id, 'added');
      insert into public.kot_items (
        restaurant_id, kot_id, bill_line_id, station_id, status, qty
      )
      values (
        actor.restaurant_id,
        ticket,
        want.id,
        want.station_id,
        'new',
        case when covered = 0 then null else (want.qty - covered)::integer end
      );
    end if;
  end loop;
  for gone in
    select has.dish, has.line_id, has.station_id
    from app.kitchen_has(old.id) as has
  loop
    remaining := coalesce((had->>gone.dish)::bigint, 0);
    if remaining > 0 then
      ticket := app.edit_ticket(actor.restaurant_id, fresh_id, gone.station_id, 'cancel');
      insert into public.kot_items (
        restaurant_id, kot_id, bill_line_id, station_id, status, qty
      )
      values (
        actor.restaurant_id, ticket, gone.line_id, gone.station_id, 'new', remaining::integer
      );
    end if;
  end loop;

  -- 4. Who, when, why, and both bills with their totals.
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values
    (
      actor.restaurant_id,
      old.id,
      actor.user_id,
      'voided',
      pg_catalog.jsonb_build_object('status', old.status, 'total_paise', old.total_paise),
      pg_catalog.jsonb_build_object(
        'status', 'void',
        'total_paise', old.total_paise,
        'reason_code', code,
        'edited_before_payment', true,
        'linked_bill_id', fresh_id,
        'linked_bill_no', fresh_no,
        'new_total_paise', fresh_total
      ),
      reason
    ),
    (
      actor.restaurant_id,
      old.id,
      actor.user_id,
      'reissued',
      pg_catalog.jsonb_build_object('status', old.status, 'total_paise', old.total_paise),
      pg_catalog.jsonb_build_object(
        'status', 'open',
        'total_paise', fresh_total,
        'reason_code', code,
        'edited_before_payment', true,
        'linked_bill_id', fresh_id,
        'linked_bill_no', fresh_no
      ),
      reason
    ),
    (
      actor.restaurant_id,
      fresh_id,
      actor.user_id,
      'placed',
      null,
      pg_catalog.jsonb_build_object(
        'status', 'open',
        'bill_no', fresh_no,
        'total_paise', fresh_total,
        'replaces_bill_id', old.id,
        'replaces_bill_no', old.bill_no
      ),
      reason
    );
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    old.id,
    'voided',
    'Bill edited before payment',
    old.bill_no || ' is now ' || fresh_no || '. ' || code::text || '. ' || reason,
    old.total_paise
  );
  perform app.restore_bill_write(previous);
  return pg_catalog.jsonb_build_object(
    'id', fresh_id,
    'bill_no', fresh_no,
    'status', 'open',
    'total_paise', fresh_total,
    'old_bill_id', old.id,
    'old_bill_no', old.bill_no,
    'old_total_paise', old.total_paise,
    'notifications', notices
  );
exception
  when others then
    perform pg_catalog.set_config('app.kot_capture', '', true);
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.edit_open_bill(uuid, jsonb, uuid[], text[], text, text, text)
  from public, anonymous;
grant execute on function app.edit_open_bill(uuid, jsonb, uuid[], text[], text, text, text)
  to authenticated;

drop function app.request_bill_action(uuid, text, text, text);

CREATE OR REPLACE FUNCTION app.request_bill_action(p_bill_id uuid, p_action text, p_reason_code text, p_reason text, p_proposed jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  request_id uuid;
  previous text;
  notices jsonb;
begin
  if p_action not in ('void', 'return', 'edit') then
    raise exception 'That bill action is not recognised' using errcode = '22023';
  end if;
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  -- An edit before payment carries the corrected order.
  if p_proposed is not null then
    if p_action <> 'edit'
      or pg_catalog.jsonb_typeof(p_proposed->'lines') is distinct from 'array'
      or pg_catalog.jsonb_array_length(p_proposed->'lines') = 0
    then
      raise exception 'Add at least one item' using errcode = '23514';
    end if;
    if bill.status <> 'open' then
      raise exception 'Only an open bill can be edited before payment' using errcode = '42501';
    end if;
    if exists (select 1 from public.payments where bill_id = bill.id) then
      raise exception 'This bill already has a payment, so it cannot be edited' using errcode = '42501';
    end if;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_action_requests (
    restaurant_id, bill_id, action, reason_code, reason, requested_by, proposed
  )
  values (actor.restaurant_id, bill.id, p_action, code, reason, actor.user_id, p_proposed)
  returning id into request_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    p_action || '_requested',
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', bill.status,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'request_id', request_id
    ),
    reason
  );
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    p_action || '_requested',
    'Bill action requested',
    bill.bill_no || ' ' || p_action || '. ' || reason,
    bill.total_paise
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', request_id,
    'status', 'pending',
    'notifications', notices
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

revoke all on function app.request_bill_action(uuid, text, text, text, jsonb) from public, anonymous;
grant execute on function app.request_bill_action(uuid, text, text, text, jsonb) to authenticated;

CREATE OR REPLACE FUNCTION app.approve_bill_action(p_request_id uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  request public.bill_action_requests%rowtype;
  result jsonb;
begin
  actor := app.require_bill_authority(p_pin, null);
  select * into request
  from public.bill_action_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null or request.status <> 'pending' then
    raise exception 'That request is not waiting for approval' using errcode = 'P0002';
  end if;
  if request.proposed is not null then
    -- A cashier's edit before payment: the corrected order they sent.
    result := app.edit_open_bill(
      request.bill_id,
      request.proposed->'lines',
      array(
        select value::uuid
        from pg_catalog.jsonb_array_elements_text(
          coalesce(request.proposed->'discount_ids', '[]'::jsonb)
        ) with ordinality as listed (value, position)
        order by position
      ),
      array(
        select value
        from pg_catalog.jsonb_array_elements_text(
          coalesce(request.proposed->'notes', '[]'::jsonb)
        ) with ordinality as listed (value, position)
        order by position
      ),
      request.proposed->>'order_note',
      request.reason_code::text,
      request.reason
    );
  else
    result := app.perform_bill_action(
      request.bill_id,
      request.action,
      request.reason_code::text,
      request.reason,
      p_pin
    );
  end if;
  update public.bill_action_requests
  set status = 'approved', resolved_by = actor.user_id
  where id = request.id;
  return result || jsonb_build_object('request_id', request.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

