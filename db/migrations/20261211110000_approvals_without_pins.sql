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
  requested_by uuid not null references neon_auth."user" (id),
  resolved_by uuid references neon_auth."user" (id),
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

revoke all on table public.discount_requests from public, anonymous, authenticated;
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

revoke all on function app.clean_reason(text) from public, anonymous, authenticated;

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
  from public, anonymous;
grant execute on function app.request_discount(uuid, text, bigint, text)
  to authenticated;

create function app.decide_discount(p_request_id uuid, p_approve boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  request public.discount_requests%rowtype;
  rule_name text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_approve is null then
    raise exception 'Approve or decline' using errcode = '23514';
  end if;
  select * into request
  from public.discount_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null
    or request.status <> 'pending'
    or request.created_at < pg_catalog.now() - interval '2 hours'
  then
    raise exception 'That request is not waiting for approval' using errcode = 'P0002';
  end if;
  update public.discount_requests
  set
    status = case when p_approve then 'approved' else 'declined' end,
    resolved_by = actor.user_id
  where id = request.id;
  if p_approve then
    insert into app.discount_approvals (
      restaurant_id, rule_id, caller_user_id, approver_user_id, expires_at, request_id
    )
    values (
      request.restaurant_id,
      request.rule_id,
      request.requested_by,
      actor.user_id,
      pg_catalog.now() + interval '1 hour',
      request.id
    );
  end if;
  select name into rule_name from public.discount_rules where id = request.rule_id;
  insert into public.notifications (
    restaurant_id, user_id, action, title, body, amount_paise
  )
  values (
    request.restaurant_id,
    request.requested_by,
    case when p_approve then 'discount_approved' else 'discount_declined' end,
    case when p_approve then 'Discount approved' else 'Discount declined' end,
    rule_name || '. ' || request.reason,
    request.subtotal_paise
  );
  return jsonb_build_object(
    'id', request.id,
    'status', case when p_approve then 'approved' else 'declined' end
  );
end;
$$;

revoke all on function app.decide_discount(uuid, boolean) from public, anonymous;
grant execute on function app.decide_discount(uuid, boolean) to authenticated;

-- The rule itself, on the bill, so no way of placing an order goes around it:
-- a discount marked for approval gets onto a bill by an owner or manager, or
-- with one approval, which is then used up. A bill that already has it keeps
-- it while items are added. The approval is written on the bill.
create function app.check_bill_discounts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  rule record;
  approval app.discount_approvals%rowtype;
begin
  if caller is null
    or pg_catalog.current_setting('app.discounts_kept', true) = 'on'
    or exists (
      select 1 from public.staff
      where user_id = caller
        and restaurant_id = new.restaurant_id
        and active
        and role in ('owner'::public.staff_role, 'manager'::public.staff_role)
    )
  then
    return null;
  end if;
  for rule in
    select marked.id, marked.name
    from public.discount_rules as marked
    where marked.id = any (new.discount_rule_ids)
      and marked.requires_manager_approval
      and (tg_op = 'INSERT' or marked.id <> all (old.discount_rule_ids))
  loop
    approval := null;
    -- used_at = now(): one order can make a bill for each counter.
    select * into approval
    from app.discount_approvals as granted
    where granted.restaurant_id = new.restaurant_id
      and granted.rule_id = rule.id
      and granted.caller_user_id = caller
      and granted.expires_at > pg_catalog.now()
      and (granted.used_at is null or granted.used_at = pg_catalog.now())
    order by granted.used_at nulls last, granted.created_at
    limit 1
    for update;
    if approval.id is null then
      raise exception 'A manager must approve the discount % first', rule.name
        using errcode = '42501';
    end if;
    update app.discount_approvals
    set used_at = pg_catalog.now(), bill_id = coalesce(bill_id, new.id)
    where id = approval.id;
    update public.discount_requests
    set status = 'used'
    where id = approval.request_id;
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, after, reason
    )
    values (
      new.restaurant_id,
      new.id,
      approval.approver_user_id,
      'discount_approved',
      jsonb_build_object(
        'rule_id', rule.id,
        'requested_by', caller,
        'total_paise', new.total_paise
      ),
      rule.name || coalesce('. ' || (
        select request.reason from public.discount_requests as request
        where request.id = approval.request_id
      ), '')
    );
  end loop;
  return null;
end;
$$;

revoke all on function app.check_bill_discounts() from public, anonymous, authenticated;

create trigger bills_check_discounts
after insert or update of discount_rule_ids on public.bills
for each row
when (cardinality(new.discount_rule_ids) > 0)
execute function app.check_bill_discounts();

-- The trigger uses up the approval. This function used up every approval the
-- cashier had for the same discount, also one for another waiting guest.
create or replace function app.place_register(p_table_id uuid, p_order_type order_type, p_lines jsonb, p_customer_id uuid, p_terminal_id uuid, p_discount_ids uuid[], p_notes text[], p_order_note text, p_floor_id uuid DEFAULT NULL::uuid, p_service_area text DEFAULT NULL::text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  placed jsonb;
begin
  perform app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  placed := app.place_order(
    p_table_id,
    p_order_type,
    p_lines,
    p_customer_id,
    p_terminal_id,
    p_discount_ids,
    p_floor_id,
    p_service_area
  );
  perform app.set_line_notes((placed->>'id')::uuid, p_notes, p_order_note);
  return placed;
end;
$$;

create or replace function app.split_bill(p_bill_id uuid, p_line_ids uuid[], p_to_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  source public.bills%rowtype;
  destination public.dining_tables%rowtype;
  new_bill uuid;
  bill_no text;
  zone text;
  year_label text;
  opened_at timestamptz := pg_catalog.now();
  previous text;
  source_items integer;
  moved integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_line_ids is null or cardinality(p_line_ids) = 0 then
    raise exception 'Choose at least one item' using errcode = '23514';
  end if;
  select * into source
  from public.bills
  where id = p_bill_id and restaurant_id = actor.restaurant_id
  for update;
  if source.id is null or source.status <> 'open' then
    raise exception 'Only an open bill can be split' using errcode = '42501';
  end if;
  select count(*) into source_items
  from public.bill_lines
  where bill_id = source.id and kind = 'item';
  if source_items <= cardinality(p_line_ids) then
    raise exception 'Leave at least one item on the original bill' using errcode = '23514';
  end if;
  select * into destination
  from public.dining_tables
  where id = p_to_table_id and restaurant_id = actor.restaurant_id;
  if destination.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.bills
    where table_id = destination.id and status = 'open'
  ) and destination.id is distinct from source.table_id then
    raise exception 'That table already has an open bill' using errcode = '23514';
  end if;

  select timezone into zone from public.restaurants where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(actor.restaurant_id, null, opened_at);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  -- A discount a manager approved for this bill stays on both halves.
  perform pg_catalog.set_config('app.discounts_kept', 'on', true);
  insert into public.bills (
    restaurant_id, bill_no, fy, order_type, table_id, status,
    subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
    business_date, discount_rule_ids, created_by
  )
  values (
    actor.restaurant_id,
    bill_no,
    year_label,
    source.order_type,
    destination.id,
    'open',
    0, 0,
    jsonb_build_object(
      'taxable_paise', 0, 'cgst_paise', 0, 'sgst_paise', 0,
      'igst_paise', 0, 'service_paise', 0, 'packaging_paise', 0
    ),
    0, 0,
    (opened_at at time zone zone)::date,
    source.discount_rule_ids,
    actor.user_id
  )
  returning id into new_bill;
  perform pg_catalog.set_config('app.discounts_kept', 'off', true);

  update public.bill_lines
  set bill_id = new_bill
  where bill_id = source.id
    and kind = 'item'
    and id = any (p_line_ids);
  get diagnostics moved = row_count;
  if moved <> cardinality(p_line_ids) then
    raise exception 'Those items are not on this bill' using errcode = 'P0002';
  end if;
  perform app.reprice_open_bill(source.id, actor.role);
  perform app.reprice_open_bill(new_bill, actor.role);
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    new_bill,
    actor.user_id,
    'split',
    jsonb_build_object('from_bill_id', source.id),
    jsonb_build_object('bill_no', bill_no, 'line_ids', to_jsonb(p_line_ids))
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', new_bill, 'bill_no', bill_no, 'table_id', destination.id);
exception
  when others then
    perform app.restore_bill_write('off');
    perform pg_catalog.set_config('app.discounts_kept', 'off', true);
    raise;
end;
$$;

-- 3. Wastage above the limit.
create or replace function app.record_wastage(p_item_id uuid, p_qty text, p_reason text, p_note text, p_photo_path text, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  movement_qty numeric;
  clean_note text := btrim(coalesce(p_note, ''));
  photo text;
  cost bigint;
  threshold bigint;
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
  -- Above the limit an owner or manager records it; anyone else asks.
  if cost > threshold
    and actor.role not in ('owner'::public.staff_role, 'manager'::public.staff_role)
  then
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
  perform app.post_wastage(item, movement_qty, p_reason, clean_note, photo, actor.user_id);
  return jsonb_build_object('ok', true, 'pending', false, 'message', 'Wastage recorded.');
end;
$$;

-- 4. A bill that changed after its print needs a reason. needs_approval keeps
-- its name for older tills: it means "ask why".
create or replace function app.bill_print_checks(p_bill bills)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  failed boolean;
begin
  -- Tried at this total and the printer said no, since the last good print.
  failed := exists (
    select 1
    from public.bill_events as event
    where event.bill_id = p_bill.id
      and event.action = 'bill_print_failed'
      and (event.after->>'total_paise')::bigint = p_bill.total_paise
      and (p_bill.printed_at is null or event.at >= p_bill.printed_at)
  ) and p_bill.printed_total_paise is distinct from p_bill.total_paise;
  return jsonb_build_object(
    'id', p_bill.id,
    'bill_no', p_bill.bill_no,
    'status', p_bill.status,
    'total_paise', p_bill.total_paise,
    'printed_total_paise', p_bill.printed_total_paise,
    'printed_at', p_bill.printed_at,
    'print_failed', failed,
    'needs_print', p_bill.status = 'open'
      and not failed
      and p_bill.printed_total_paise is distinct from p_bill.total_paise,
    'needs_approval', p_bill.status = 'open'
      and p_bill.changed_after_print
  );
end;
$$;

-- Null comes only from a till on 0.4.0, which cannot send a reason. It is
-- refused later, with the migration that takes the PIN functions away.
create function app.print_change_reason(p_reason text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  reason text := app.clean_reason(p_reason);
begin
  if p_reason is null then
    return 'Old till version';
  end if;
  if reason is null then
    raise exception 'Say why the bill changed after it was printed'
      using errcode = '23514';
  end if;
  return reason;
end;
$$;

revoke all on function app.print_change_reason(text) from public, anonymous, authenticated;

drop function app.settle_bill(uuid, jsonb, text);

create function app.settle_bill(p_bill_id uuid, p_payments jsonb, p_manager_pin text default null, p_change_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  channel public.payment_channels%rowtype;
  method text;
  amount bigint;
  paid bigint := 0;
  utr text;
  no_utr boolean;
  no_utr_reason text;
  reference text;
  chosen_channel uuid;
  previous text;
  settled boolean;
  print_state jsonb;
  change_reason text;
  highest_print bigint;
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

  -- The guest holds paper with another total: print again, and say why it
  -- changed. A failed print counts as tried, so the printer never blocks.
  print_state := app.bill_print_checks(bill);
  if bill.printed_total_paise is not null and (print_state->>'needs_print')::boolean then
    raise exception 'The bill changed after it was printed. Print it again.'
      using errcode = '42501';
  end if;
  if (print_state->>'needs_approval')::boolean then
    change_reason := app.print_change_reason(p_change_reason);
    select max((event.after->>'total_paise')::bigint) into highest_print
    from public.bill_events as event
    where event.bill_id = bill.id and event.action = 'bill_printed';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if change_reason is not null then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id,
      bill.id,
      actor.user_id,
      'print_change_approved',
      jsonb_build_object(
        'printed_total_paise', bill.printed_total_paise,
        'highest_printed_paise', highest_print
      ),
      jsonb_build_object('total_paise', bill.total_paise, 'settled_by', actor.user_id),
      change_reason
    );
  end if;
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    no_utr := false;
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' and utr is null then
      no_utr := true;
      no_utr_reason := btrim(coalesce(payment->>'no_utr_reason', ''));
      if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
        raise exception 'Choose why there is no UTR' using errcode = '23514';
      end if;
      perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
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
      'captured',
      chosen_channel,
      case when method = 'upi' then utr end,
      actor.user_id,
      pg_catalog.now(),
      no_utr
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
$$;

revoke all on function app.settle_bill(uuid, jsonb, text, text) from public, anonymous;
grant execute on function app.settle_bill(uuid, jsonb, text, text) to authenticated;

drop function app.exception_summary(date, date);

create function app.exception_summary(
  p_from date,
  p_to date,
  p_print_changes boolean default false
)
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
    select event.actor_id, 'upi_no_utr', coalesce((event.after ->> 'amount_paise')::bigint, 0)
    from public.bill_events as event
    where event.restaurant_id = actor.restaurant_id
      and event.action = 'upi_confirmed_without_utr'
      and (event.at at time zone zone)::date between p_from and p_to
    union all
    -- Paid after the total on paper changed. The amount is how much less was
    -- paid than on the highest print, the case worth looking at.
    select
      coalesce((event.after ->> 'settled_by')::uuid, event.actor_id),
      'print_change',
      greatest(
        coalesce((event.before ->> 'highest_printed_paise')::bigint, 0)
          - coalesce((event.after ->> 'total_paise')::bigint, 0),
        0
      )
    from public.bill_events as event
    where p_print_changes
      and event.restaurant_id = actor.restaurant_id
      and event.action = 'print_change_approved'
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
      coalesce(sum(amount) filter (where kind = 'upi_no_utr'), 0) as upi_no_utr_paise,
      count(*) filter (where kind = 'print_change') as print_change_count,
      coalesce(sum(amount) filter (where kind = 'print_change'), 0) as print_change_paise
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
        -- Older tills refuse a key they do not know.
        || case
          when p_print_changes then jsonb_build_object(
            'printChangeCount', per_staff.print_change_count,
            'printChangePaise', per_staff.print_change_paise
          )
          else '{}'::jsonb
        end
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

revoke all on function app.exception_summary(date, date, boolean) from public, anonymous;
grant execute on function app.exception_summary(date, date, boolean) to authenticated;

-- 5. Attendance: click the card and confirm.
alter table public.attendance_entries
  add column recorded_by uuid references neon_auth."user" (id),
  add column clock_out_recorded_by uuid references neon_auth."user" (id);

comment on column public.attendance_entries.recorded_by is
  'Who was signed in when this clock-in was recorded. Null before version 0.5.0.';
comment on column public.attendance_entries.clock_out_recorded_by is
  'Who was signed in when this clock-out was recorded.';

create or replace function app.clock_in(p_pin text, p_ip text, p_latitude double precision, p_longitude double precision, p_user_id uuid DEFAULT NULL::uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.staff%rowtype;
  client_ip inet;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  client_ip := app.enforce_attendance_place(
    actor.restaurant_id, p_ip, p_latitude, p_longitude
  );

  -- The PIN is not used any more. The card that was clicked says who it is
  -- for; recorded_by says whose sign-in it was done on.
  if p_user_id is null then
    person := actor;
  else
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.user_id = p_user_id
      and staff_row.active;
    if person.id is null then
      raise exception 'Team member was not found' using errcode = 'P0002';
    end if;
  end if;

  if exists (
    select 1 from public.attendance_entries
    where user_id = person.user_id and clock_out_at is null
  ) then
    raise exception 'Clock out before clocking in again' using errcode = '23505';
  end if;

  insert into public.attendance_entries (
    restaurant_id, user_id, method, clock_in_ip, business_date, recorded_by
  )
  values (
    actor.restaurant_id,
    person.user_id,
    'tap',
    client_ip,
    app.restaurant_today(actor.restaurant_id),
    actor.user_id
  )
  returning id into saved;
  return jsonb_build_object('entryId', saved, 'method', 'tap', 'open', true);
end;
$$;

create or replace function app.clock_out(p_pin text, p_ip text, p_latitude double precision, p_longitude double precision, p_user_id uuid DEFAULT NULL::uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.staff%rowtype;
  client_ip inet;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  client_ip := app.enforce_attendance_place(
    actor.restaurant_id, p_ip, p_latitude, p_longitude
  );

  -- The PIN is not used any more. The card that was clicked says who it is
  -- for; recorded_by says whose sign-in it was done on.
  if p_user_id is null then
    person := actor;
  else
    select * into person
    from public.staff as staff_row
    where staff_row.restaurant_id = actor.restaurant_id
      and staff_row.user_id = p_user_id
      and staff_row.active;
    if person.id is null then
      raise exception 'Team member was not found' using errcode = 'P0002';
    end if;
  end if;

  update public.attendance_entries
  set
    clock_out_at = pg_catalog.now(),
    clock_out_ip = client_ip,
    clock_out_recorded_by = actor.user_id
  where user_id = person.user_id
    and restaurant_id = actor.restaurant_id
    and clock_out_at is null
  returning id into saved;
  if saved is null then
    raise exception 'That person is not clocked in' using errcode = 'P0002';
  end if;
  return jsonb_build_object('entryId', saved, 'open', false);
end;
$$;

drop function app.attendance_month(integer, integer);

create function app.attendance_month(
  p_year integer,
  p_month integer,
  p_recorders boolean default false
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  month_start date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_year is null or p_month is null or p_month < 1 or p_month > 12 then
    raise exception 'Enter a month' using errcode = '23514';
  end if;
  month_start := make_date(p_year, p_month, 1);
  return jsonb_build_object(
    'year', p_year,
    'month', p_month,
    'people', coalesce((
      select jsonb_agg(jsonb_build_object(
        'userId', summary.user_id,
        'displayName', summary.display_name,
        'role', summary.role,
        'punches', summary.punches,
        'minutes', summary.minutes
      )
      -- Older tills refuse a key they do not know.
      || case
        when p_recorders then jsonb_build_object('recordedBy', coalesce((
          select jsonb_agg(
            jsonb_build_object('name', other.name, 'count', other.punches)
            order by other.name
          )
          from (
            select
              coalesce(nullif(btrim(recorder.display_name), ''), 'Unknown staff') as name,
              count(*)::integer as punches
            from public.attendance_entries as entry
            cross join lateral (
              values (entry.recorded_by), (entry.clock_out_recorded_by)
            ) as punch (recorder_id)
            left join public.staff as recorder on recorder.user_id = punch.recorder_id
            where entry.restaurant_id = actor.restaurant_id
              and entry.user_id = summary.user_id
              and entry.business_date >= month_start
              and entry.business_date < (month_start + interval '1 month')::date
              and punch.recorder_id <> entry.user_id
            group by 1
          ) as other
        ), '[]'::jsonb))
        else '{}'::jsonb
      end
      order by summary.display_name, summary.role)
      from (
        select
          entry.user_id,
          coalesce(nullif(btrim(staff_row.display_name), ''), initcap(staff_row.role::text)) as display_name,
          staff_row.role::text as role,
          count(*)::integer as punches,
          coalesce(sum(
            extract(epoch from (coalesce(entry.clock_out_at, pg_catalog.now()) - entry.clock_in_at)) / 60
          ), 0)::integer as minutes
        from public.attendance_entries as entry
        join public.staff as staff_row on staff_row.user_id = entry.user_id
        where entry.restaurant_id = actor.restaurant_id
          and entry.business_date >= month_start
          and entry.business_date < (month_start + interval '1 month')::date
        group by entry.user_id, staff_row.display_name, staff_row.role
      ) as summary
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.attendance_month(integer, integer, boolean) from public, anonymous;
grant execute on function app.attendance_month(integer, integer, boolean) to authenticated;
