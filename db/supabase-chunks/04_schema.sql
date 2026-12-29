create or replace function app.insert_composed_line(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_line jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.bill_lines (
    restaurant_id,
    bill_id,
    kind,
    menu_item_id,
    variant_id,
    category_id,
    item_name,
    variant_name,
    addon_snapshot,
    qty,
    unit_price_paise,
    tax_rate_bp,
    tax_inclusive,
    line_discount_paise,
    tax_paise,
    line_total_paise,
    sort_order
  )
  values (
    p_restaurant_id,
    p_bill_id,
    (p_line->>'kind')::public.bill_line_kind,
    nullif(p_line->>'menu_item_id', '')::uuid,
    nullif(p_line->>'variant_id', '')::uuid,
    nullif(p_line->>'category_id', '')::uuid,
    coalesce(p_line->>'item_name', ''),
    coalesce(p_line->>'variant_name', ''),
    coalesce(p_line->'addon_snapshot', '[]'::jsonb),
    (p_line->>'qty')::integer,
    (p_line->>'unit_price_paise')::bigint,
    (p_line->>'tax_rate_bp')::integer,
    coalesce((p_line->>'tax_inclusive')::boolean, false),
    (p_line->>'line_discount_paise')::bigint,
    (p_line->>'tax_paise')::bigint,
    (p_line->>'line_total_paise')::bigint,
    (p_line->>'sort_order')::integer
  );
end;
$$;

create or replace function app.preview_bill(
  p_lines jsonb,
  p_order_type public.order_type,
  p_discount_ids uuid[]
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
    p_discount_ids
  ) || jsonb_build_object('order_type', p_order_type);
end;
$$;

create or replace function app.place_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_order_type = 'dine_in' and p_table_id is null then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  if p_table_id is not null and not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if p_customer_id is not null and not exists (
    select 1 from public.customers
    where id = p_customer_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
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
$$;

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

  fresh := app.snapshot_lines(actor.restaurant_id, bill.order_type, p_lines);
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

create or replace function app.settle_bill(p_bill_id uuid, p_payments jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  method text;
  amount bigint;
  paid bigint := 0;
  previous text;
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
    amount := (payment->>'amount_paise')::bigint;
    paid := paid + amount;
  end loop;
  if paid <> bill.total_paise then
    raise exception 'Payments must equal the bill total' using errcode = '23514';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    insert into public.payments (
      restaurant_id, bill_id, amount_paise, method, reference, status
    )
    values (
      actor.restaurant_id,
      bill.id,
      (payment->>'amount_paise')::bigint,
      (payment->>'method')::public.payment_method,
      nullif(payment->>'reference', ''),
      'captured'
    );
  end loop;
  update public.bills
  set status = 'settled', settled_by = actor.user_id
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'settled',
    jsonb_build_object('status', 'open', 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'settled', 'total_paise', bill.total_paise, 'paid_paise', paid)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', 'settled',
    'total_paise', bill.total_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.change_bill_status(
  p_bill_id uuid,
  p_reason text,
  p_to public.bill_status,
  p_action text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
  reason text := btrim(coalesce(p_reason, ''));
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if p_to = 'void' and bill.status not in ('open', 'settled') then
    raise exception 'This bill cannot be voided' using errcode = '42501';
  end if;
  if p_to = 'returned' and bill.status <> 'settled' then
    raise exception 'Only a settled bill can be returned' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set status = p_to
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    p_action,
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', p_to, 'total_paise', bill.total_paise),
    reason
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', p_to,
    'total_paise', bill.total_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.void_bill(p_bill_id uuid, p_reason text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.change_bill_status(p_bill_id, p_reason, 'void', 'voided');
$$;

create or replace function app.return_bill(p_bill_id uuid, p_reason text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.change_bill_status(p_bill_id, p_reason, 'returned', 'returned');
$$;

revoke all on function app.round_div(bigint, bigint) from public, anon, authenticated;
revoke all on function app.financial_year(timestamptz, text) from public;
revoke all on function app.billing_actor(variadic public.staff_role[]) from public;
revoke all on function app.menu_price_paise(uuid, public.order_type, uuid, uuid, bigint) from public;
revoke all on function app.with_bill_write(text) from public;
revoke all on function app.restore_bill_write(text) from public;
revoke all on function app.allocate_bill_no(uuid, uuid, timestamptz) from public;
revoke all on function app.snapshot_lines(uuid, public.order_type, jsonb) from public;
revoke all on function app.compose_bill(uuid, public.staff_role, jsonb, uuid[]) from public;
revoke all on function app.insert_composed_line(uuid, uuid, jsonb) from public;
revoke all on function app.change_bill_status(uuid, text, public.bill_status, text) from public;
revoke all on function app.preview_bill(jsonb, public.order_type, uuid[]) from public;
revoke all on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) from public;
revoke all on function app.add_items(uuid, jsonb) from public;
revoke all on function app.settle_bill(uuid, jsonb) from public;
revoke all on function app.void_bill(uuid, text) from public;
revoke all on function app.return_bill(uuid, text) from public;

grant execute on function app.financial_year(timestamptz, text) to authenticated, service_role;
grant execute on function app.preview_bill(jsonb, public.order_type, uuid[]) to authenticated, service_role;
grant execute on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) to authenticated, service_role;
grant execute on function app.add_items(uuid, jsonb) to authenticated, service_role;
grant execute on function app.settle_bill(uuid, jsonb) to authenticated, service_role;
grant execute on function app.void_bill(uuid, text) to authenticated, service_role;
grant execute on function app.return_bill(uuid, text) to authenticated, service_role;

-- >>> 20261124125242_table_service.sql
-- Table status follows bills and reservations. Staff cannot write tables or tokens directly.

create type public.table_status as enum (
  'free',
  'occupied',
  'bill_requested',
  'reserved'
);

alter table public.dining_tables
add column status public.table_status not null default 'free',
add column sort_order integer not null default 0;

alter table public.bill_events
alter column actor_id drop not null;

create table app.table_reservations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  note text,
  active boolean not null default true,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now()
);

create index table_reservations_table_id_idx
  on app.table_reservations (table_id)
  where active;

alter table app.table_reservations enable row level security;
alter table app.table_reservations force row level security;
revoke all on table app.table_reservations from anon, authenticated, public, service_role;

drop policy tenant_isolation on public.dining_tables;

create policy tenant_read on public.dining_tables
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create or replace function app.refresh_table_status(p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  next_status public.table_status;
begin
  if p_table_id is null then
    return;
  end if;

  if exists (
    select 1
    from public.bills as bill
    join public.bill_events as event on event.bill_id = bill.id
    where bill.table_id = p_table_id
      and bill.status = 'open'
      and event.action = 'bill_requested'
  ) then
    next_status := 'bill_requested';
  elsif exists (
    select 1
    from public.bills as bill
    where bill.table_id = p_table_id
      and bill.status = 'open'
  ) then
    next_status := 'occupied';
  elsif exists (
    select 1
    from app.table_reservations as reservation
    where reservation.table_id = p_table_id
      and reservation.active
  ) then
    next_status := 'reserved';
  else
    next_status := 'free';
  end if;

  update public.dining_tables
  set status = next_status
  where id = p_table_id
    and status is distinct from next_status;
end;
$$;

create or replace function app.touch_table_from_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    perform app.refresh_table_status(old.table_id);
    return old;
  end if;
  if tg_op = 'UPDATE' then
    perform app.refresh_table_status(old.table_id);
  end if;
  perform app.refresh_table_status(new.table_id);
  return new;
end;
$$;

create trigger bills_refresh_table_status
after insert or update of table_id, status on public.bills
for each row execute function app.touch_table_from_bill();

create trigger bills_refresh_table_status_delete
after delete on public.bills
for each row execute function app.touch_table_from_bill();

create or replace function app.touch_table_from_bill_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated uuid;
begin
  select table_id into seated
  from public.bills
  where id = new.bill_id;
  perform app.refresh_table_status(seated);
  return new;
end;
$$;

create trigger bill_events_refresh_table_status
after insert on public.bill_events
for each row execute function app.touch_table_from_bill_event();

create or replace function app.reprice_open_bill(
  p_bill_id uuid,
  p_role public.staff_role
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  existing jsonb;
  composed jsonb;
  line jsonb;
  previous text;
begin
  select * into bill from public.bills where id = p_bill_id;
  if bill.id is null or bill.status <> 'open' then
    raise exception 'Items can be moved only while the bill is open' using errcode = '42501';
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

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  delete from public.bill_lines
  where bill_id = bill.id
    and kind <> 'item';

  if jsonb_array_length(existing) = 0 then
    update public.bills
    set
      subtotal_paise = 0,
      discount_paise = 0,
      tax_breakup = jsonb_build_object(
        'taxable_paise', 0,
        'cgst_paise', 0,
        'sgst_paise', 0,
        'igst_paise', 0,
        'service_paise', 0,
        'packaging_paise', 0
      ),
      round_off_paise = 0,
      total_paise = 0
    where id = bill.id;
  else
    composed := app.compose_bill(
      bill.restaurant_id,
      p_role,
      existing,
      bill.discount_rule_ids
    );
    for line in select value from jsonb_array_elements(composed->'lines')
    loop
      if line->>'kind' <> 'item' then
        perform app.insert_composed_line(bill.restaurant_id, bill.id, line);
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
  end if;
  perform app.restore_bill_write(previous);
end;
$$;

create or replace function app.open_table(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  existing uuid;
  existing_no text;
  bill_id uuid;
  bill_no text;
  zone text;
  year_label text;
  opened_at timestamptz := pg_catalog.now();
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id;
  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  select public.bills.id, public.bills.bill_no into existing, existing_no
  from public.bills
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and status = 'open'
  order by created_at
  limit 1;
  if existing is not null then
    return jsonb_build_object(
      'id', existing,
      'bill_no', existing_no,
      'table_id', seated.id,
      'continued', true
    );
  end if;

  select timezone into zone from public.restaurants where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(actor.restaurant_id, null, opened_at);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bills (
    restaurant_id,
    bill_no,
    fy,
    order_type,
    table_id,
    status,
    subtotal_paise,
    discount_paise,
    tax_breakup,
    round_off_paise,
    total_paise,
    business_date,
    created_by
  )
  values (
    actor.restaurant_id,
    bill_no,
    year_label,
    'dine_in',
    seated.id,
    'open',
    0,
    0,
    jsonb_build_object(
      'taxable_paise', 0,
      'cgst_paise', 0,
      'sgst_paise', 0,
      'igst_paise', 0,
      'service_paise', 0,
      'packaging_paise', 0
    ),
    0,
    0,
    (opened_at at time zone zone)::date,
    actor.user_id
  )
  returning id into bill_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, after
  )
  values (
    actor.restaurant_id,
    bill_id,
    actor.user_id,
    'placed',
    jsonb_build_object('status', 'open', 'bill_no', bill_no, 'table_id', seated.id)
  );
  update app.table_reservations
  set active = false
  where table_id = seated.id
    and active;
  perform app.refresh_table_status(seated.id);
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill_id,
    'bill_no', bill_no,
    'table_id', seated.id,
    'continued', false
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.move_table(p_bill_id uuid, p_to_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  destination public.dining_tables%rowtype;
  previous text;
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
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null or bill.status <> 'open' then
    raise exception 'Only an open bill can move' using errcode = '42501';
  end if;
  select * into destination
  from public.dining_tables
  where id = p_to_table_id
    and restaurant_id = actor.restaurant_id;
  if destination.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if destination.id = bill.table_id then
    raise exception 'Choose a different table' using errcode = '23514';
  end if;
  if exists (
    select 1 from public.bills
    where table_id = destination.id
      and status = 'open'
      and id <> bill.id
  ) then
    raise exception 'That table already has an open bill' using errcode = '23514';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills set table_id = destination.id where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'moved',
    jsonb_build_object('table_id', bill.table_id),
    jsonb_build_object('table_id', destination.id)
  );
  update app.table_reservations
  set active = false
  where table_id = destination.id
    and active;
  perform app.refresh_table_status(bill.table_id);
  perform app.refresh_table_status(destination.id);
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', bill.id, 'table_id', destination.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;