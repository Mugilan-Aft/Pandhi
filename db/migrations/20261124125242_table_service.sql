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

create or replace function app.merge_tables(p_target_bill_id uuid, p_source_bill_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  target public.bills%rowtype;
  source public.bills%rowtype;
  previous text;
  moved integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_target_bill_id = p_source_bill_id then
    raise exception 'Choose two different bills' using errcode = '23514';
  end if;
  select * into target
  from public.bills
  where id = p_target_bill_id and restaurant_id = actor.restaurant_id
  for update;
  select * into source
  from public.bills
  where id = p_source_bill_id and restaurant_id = actor.restaurant_id
  for update;
  if target.id is null or source.id is null
    or target.status <> 'open' or source.status <> 'open'
  then
    raise exception 'Only open bills can be merged' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bill_lines
  set bill_id = target.id
  where bill_id = source.id
    and kind = 'item';
  get diagnostics moved = row_count;
  if moved = 0 then
    raise exception 'The other bill has no items to merge' using errcode = '23514';
  end if;
  delete from public.bill_lines
  where bill_id = source.id
    and kind <> 'item';
  perform app.reprice_open_bill(target.id, actor.role);
  update public.bills set status = 'void' where id = source.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    source.id,
    actor.user_id,
    'merged',
    jsonb_build_object('status', 'open', 'total_paise', source.total_paise),
    jsonb_build_object('status', 'void', 'into_bill_id', target.id),
    'Merged into ' || target.bill_no
  );
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    target.id,
    actor.user_id,
    'merged',
    jsonb_build_object('total_paise', target.total_paise),
    jsonb_build_object('from_bill_id', source.id)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', target.id, 'voided_bill_id', source.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.transfer_lines(
  p_from_bill_id uuid,
  p_to_bill_id uuid,
  p_line_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  source public.bills%rowtype;
  target public.bills%rowtype;
  previous text;
  moved integer;
  source_items integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_from_bill_id = p_to_bill_id then
    raise exception 'Choose two different bills' using errcode = '23514';
  end if;
  if p_line_ids is null or cardinality(p_line_ids) = 0 then
    raise exception 'Choose at least one item' using errcode = '23514';
  end if;
  select * into source
  from public.bills
  where id = p_from_bill_id and restaurant_id = actor.restaurant_id
  for update;
  select * into target
  from public.bills
  where id = p_to_bill_id and restaurant_id = actor.restaurant_id
  for update;
  if source.id is null or target.id is null
    or source.status <> 'open' or target.status <> 'open'
  then
    raise exception 'Items can be moved only between open bills' using errcode = '42501';
  end if;

  select count(*) into source_items
  from public.bill_lines
  where bill_id = source.id
    and kind = 'item';
  if source_items <= cardinality(p_line_ids) then
    raise exception 'Leave at least one item on the original bill' using errcode = '23514';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bill_lines
  set bill_id = target.id
  where bill_id = source.id
    and kind = 'item'
    and id = any (p_line_ids);
  get diagnostics moved = row_count;
  if moved <> cardinality(p_line_ids) then
    raise exception 'Those items are not on this bill' using errcode = 'P0002';
  end if;
  perform app.reprice_open_bill(source.id, actor.role);
  perform app.reprice_open_bill(target.id, actor.role);
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values
    (
      actor.restaurant_id,
      source.id,
      actor.user_id,
      'items_transferred',
      jsonb_build_object('total_paise', source.total_paise),
      jsonb_build_object('to_bill_id', target.id, 'line_ids', to_jsonb(p_line_ids))
    ),
    (
      actor.restaurant_id,
      target.id,
      actor.user_id,
      'items_transferred',
      jsonb_build_object('total_paise', target.total_paise),
      jsonb_build_object('from_bill_id', source.id, 'line_ids', to_jsonb(p_line_ids))
    );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('from_bill_id', source.id, 'to_bill_id', target.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.split_bill(
  p_bill_id uuid,
  p_line_ids uuid[],
  p_to_table_id uuid
)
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
    raise;
end;
$$;

create or replace function app.reserve_table(p_table_id uuid, p_note text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  select * into seated
  from public.dining_tables
  where id = p_table_id and restaurant_id = actor.restaurant_id;
  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.bills
    where table_id = seated.id and status = 'open'
  ) then
    raise exception 'An open bill cannot be reserved' using errcode = '23514';
  end if;
  update app.table_reservations
  set active = false
  where table_id = seated.id and active;
  insert into app.table_reservations (restaurant_id, table_id, note, created_by)
  values (actor.restaurant_id, seated.id, nullif(btrim(coalesce(p_note, '')), ''), actor.user_id);
  perform app.refresh_table_status(seated.id);
  return jsonb_build_object('table_id', seated.id, 'status', 'reserved');
end;
$$;

create or replace function app.release_table(p_table_id uuid)
returns jsonb
language plpgsql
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
  if not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  update app.table_reservations
  set active = false
  where table_id = p_table_id and restaurant_id = actor.restaurant_id and active;
  perform app.refresh_table_status(p_table_id);
  return jsonb_build_object('table_id', p_table_id, 'status', 'free');
end;
$$;

create or replace function app.rotate_table_qr(p_table_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  next_token text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  next_token := encode(extensions.gen_random_bytes(16), 'hex');
  update public.dining_tables
  set qr_token = next_token
  where id = p_table_id
    and restaurant_id = actor.restaurant_id;
  if not found then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  return next_token;
end;
$$;

create or replace function app.table_for_token(p_qr_token text)
returns jsonb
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
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'name', seated.name,
    'status', seated.status
  );
end;
$$;

create or replace function app.request_bill(p_qr_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  bill public.bills%rowtype;
  previous text;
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
  select * into bill
  from public.bills
  where table_id = seated.id
    and status = 'open'
  order by created_at
  limit 1;
  if bill.id is null then
    raise exception 'This table has no open bill' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    seated.restaurant_id,
    bill.id,
    auth.uid(),
    'bill_requested',
    jsonb_build_object('status', seated.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'bill_requested', 'total_paise', bill.total_paise)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'name', seated.name,
    'status', 'bill_requested',
    'bill_no', bill.bill_no
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

alter table public.dining_tables replica identity full;
alter table public.bills replica identity full;

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

revoke all on function app.refresh_table_status(uuid) from public, anon, authenticated;
revoke all on function app.touch_table_from_bill() from public, anon, authenticated;
revoke all on function app.touch_table_from_bill_event() from public, anon, authenticated;
revoke all on function app.reprice_open_bill(uuid, public.staff_role) from public, anon, authenticated;
revoke all on function app.open_table(uuid) from public;
revoke all on function app.move_table(uuid, uuid) from public;
revoke all on function app.merge_tables(uuid, uuid) from public;
revoke all on function app.transfer_lines(uuid, uuid, uuid[]) from public;
revoke all on function app.split_bill(uuid, uuid[], uuid) from public;
revoke all on function app.reserve_table(uuid, text) from public;
revoke all on function app.release_table(uuid) from public;
revoke all on function app.rotate_table_qr(uuid) from public;
revoke all on function app.table_for_token(text) from public;
revoke all on function app.request_bill(text) from public;

grant execute on function app.open_table(uuid) to authenticated, service_role;
grant execute on function app.move_table(uuid, uuid) to authenticated, service_role;
grant execute on function app.merge_tables(uuid, uuid) to authenticated, service_role;
grant execute on function app.transfer_lines(uuid, uuid, uuid[]) to authenticated, service_role;
grant execute on function app.split_bill(uuid, uuid[], uuid) to authenticated, service_role;
grant execute on function app.reserve_table(uuid, text) to authenticated, service_role;
grant execute on function app.release_table(uuid) to authenticated, service_role;
grant execute on function app.rotate_table_qr(uuid) to authenticated, service_role;
grant usage on schema app to anon;
grant execute on function app.table_for_token(text) to anon, authenticated, service_role;
grant execute on function app.request_bill(text) to anon, authenticated, service_role;
