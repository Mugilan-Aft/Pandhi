-- >>> 20261128193000_inventory_batch_count_and_wastage_default.sql
-- Batch physical stock count RPC (single atomic transaction) and most-used wastage reason default in inventory_snapshot.

create or replace function app.record_stock_counts_batch(
  p_entries jsonb,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  entry jsonb;
  counted numeric;
  on_hand_qty numeric;
  variance numeric;
  clean_note text := btrim(coalesce(p_note, ''));
  saved_count integer := 0;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  if char_length(clean_note) > 500 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  if p_entries is null or jsonb_typeof(p_entries) <> 'array' or jsonb_array_length(p_entries) = 0 then
    raise exception 'Enter the counted quantity' using errcode = '22023';
  end if;

  for entry in
    select value
    from jsonb_array_elements(p_entries)
    order by value->>'itemId'
  loop
    counted := app.parse_qty(entry->>'counted', 'nonnegative');
    item := app.lock_item((entry->>'itemId')::uuid, actor.restaurant_id);
    on_hand_qty := app.stock_on_hand(item.id);
    variance := counted - on_hand_qty;

    insert into public.stock_counts (
      restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
    )
    values (
      item.restaurant_id,
      item.id,
      on_hand_qty,
      counted,
      variance,
      nullif(clean_note, ''),
      actor.user_id
    );

    if variance <> 0 then
      insert into public.stock_movements (
        restaurant_id, item_id, movement_type, qty, reason, created_by
      )
      values (
        item.restaurant_id,
        item.id,
        'count',
        variance,
        coalesce(nullif(clean_note, ''), 'Physical count'),
        actor.user_id
      );
      perform app.note_low_stock(item.id, variance);
    end if;

    saved_count := saved_count + 1;
  end loop;

  return jsonb_build_object('ok', true, 'count', saved_count);
end;
$$;

create or replace function app.inventory_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  top_reason text;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  );

  select reason into top_reason
  from (
    select reason
    from public.stock_wastage
    where restaurant_id = actor.restaurant_id
    union all
    select reason
    from public.wastage_requests
    where restaurant_id = actor.restaurant_id
  ) as events
  group by reason
  order by count(*) desc, reason asc
  limit 1;

  select jsonb_build_object(
    'defaultWastageReason', coalesce(top_reason, 'spoilage'),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', item.id,
        'name', item.name,
        'itemType', item.item_type,
        'baseUnit', item.base_unit,
        'purchaseUnit', item.purchase_unit,
        'conversionFactor', app.qty_text(item.conversion_factor),
        'onHand', app.qty_text(coalesce(hand.on_hand, 0)),
        'minLevel', app.qty_text(item.min_level),
        'avgCostPaise', item.avg_cost_paise,
        'low', coalesce(hand.on_hand, 0) < item.min_level
      ) order by item.name)
      from public.inventory_items as item
      left join public.inventory_on_hand as hand on hand.item_id = item.id
      where item.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'counts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', counted.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'systemQty', app.qty_text(counted.system_qty),
        'countedQty', app.qty_text(counted.counted_qty),
        'varianceQty', app.qty_text(counted.variance_qty),
        'note', coalesce(counted.note, '')
      ) order by counted.created_at desc)
      from (
        select *
        from public.stock_counts
        where restaurant_id = actor.restaurant_id
        order by created_at desc
        limit 20
      ) as counted
      join public.inventory_items as item on item.id = counted.item_id
    ), '[]'::jsonb),
    'wastageByReason', coalesce((
      select jsonb_agg(jsonb_build_object(
        'reason', rolled.reason,
        'qty', app.qty_text(rolled.qty),
        'costPaise', rolled.cost_paise
      ) order by rolled.reason)
      from (
        select reason, sum(qty_base) as qty, sum(cost_paise) as cost_paise
        from public.stock_wastage
        where restaurant_id = actor.restaurant_id
        group by reason
      ) as rolled
    ), '[]'::jsonb),
    'pending', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', request.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'qty', app.qty_text(request.qty_base),
        'reason', request.reason,
        'costPaise', request.cost_paise,
        'note', coalesce(request.note, ''),
        'hasPhoto', request.photo_path is not null
      ) order by request.created_at)
      from public.wastage_requests as request
      join public.inventory_items as item on item.id = request.item_id
      where request.restaurant_id = actor.restaurant_id
        and request.status = 'pending'
    ), '[]'::jsonb)
  )
  into result;
  return result;
end;
$$;

revoke all on function app.record_stock_counts_batch(jsonb, text) from public, anon;
grant execute on function app.record_stock_counts_batch(jsonb, text) to authenticated, service_role;

-- >>> 20261128213000_floor_and_table_management.sql
-- Floor & Table management: floor ordering, table seats, soft active flag,
-- owner/manager floor & table RPCs, tighter RLS, and inactive-table QR/booking guards.

alter table public.floors
  add column if not exists sort_order integer not null default 0;

with ordered as (
  select
    id,
    row_number() over (partition by restaurant_id order by name, created_at) as rn
  from public.floors
)
update public.floors as f
set sort_order = ordered.rn
from ordered
where f.id = ordered.id
  and f.sort_order = 0;

alter table public.dining_tables
  add column if not exists seats integer not null default 4
    constraint dining_tables_seats_chk check (seats between 1 and 99),
  add column if not exists active boolean not null default true;

create index if not exists dining_tables_active_idx
  on public.dining_tables (restaurant_id, floor_id, sort_order)
  where active;

drop policy if exists tenant_isolation on public.floors;
drop policy if exists tenant_read on public.floors;
drop policy if exists tenant_manage on public.floors;

create policy tenant_read on public.floors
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

create policy tenant_manage on public.floors
for all to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);

revoke delete on table public.dining_tables from authenticated, anon, public;

create or replace function app.save_floor(
  p_floor_id uuid default null,
  p_name text default null
)
returns public.floors
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  cleaned_name text := left(btrim(coalesce(p_name, '')), 60);
  next_order integer;
  saved public.floors%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if cleaned_name = '' then
    raise exception 'Floor name is required' using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.floors
    where restaurant_id = actor.restaurant_id
      and lower(name) = lower(cleaned_name)
      and (p_floor_id is null or id <> p_floor_id)
  ) then
    raise exception 'A floor with that name already exists' using errcode = '23505';
  end if;

  if p_floor_id is null then
    select coalesce(pg_catalog.max(sort_order), 0) + 1 into next_order
    from public.floors
    where restaurant_id = actor.restaurant_id;

    insert into public.floors (restaurant_id, name, sort_order)
    values (actor.restaurant_id, cleaned_name, next_order)
    returning * into saved;
  else
    update public.floors
    set name = cleaned_name
    where id = p_floor_id
      and restaurant_id = actor.restaurant_id
    returning * into saved;

    if saved.id is null then
      raise exception 'Floor was not found' using errcode = 'P0002';
    end if;
  end if;

  return saved;
end;
$$;

create or replace function app.reorder_floors(p_floor_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  idx integer;
  fid uuid;
  owned_count integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_floor_ids is null or array_length(p_floor_ids, 1) is null then
    raise exception 'Choose floors to reorder' using errcode = '22023';
  end if;

  select count(*)::integer into owned_count
  from public.floors
  where restaurant_id = actor.restaurant_id
    and id = any(p_floor_ids);

  if owned_count <> array_length(p_floor_ids, 1) then
    raise exception 'Floor was not found' using errcode = 'P0002';
  end if;

  for idx in 1..array_length(p_floor_ids, 1) loop
    fid := p_floor_ids[idx];
    update public.floors
    set sort_order = idx
    where id = fid
      and restaurant_id = actor.restaurant_id;
  end loop;
end;
$$;

create or replace function app.delete_floor(p_floor_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );

  if not exists (
    select 1
    from public.floors
    where id = p_floor_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Floor was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.dining_tables
    where floor_id = p_floor_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Move or remove all tables on this floor before deleting it' using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.bills as b
    join public.dining_tables as t on t.id = b.table_id
    where t.floor_id = p_floor_id
      and b.restaurant_id = actor.restaurant_id
  ) then
    raise exception 'This floor has linked bills and cannot be deleted' using errcode = '23514';
  end if;

  delete from public.floors
  where id = p_floor_id
    and restaurant_id = actor.restaurant_id;
end;
$$;

create or replace function app.save_table(
  p_table_id uuid default null,
  p_floor_id uuid default null,
  p_name text default null,
  p_seats integer default 4
)
returns public.dining_tables
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  cleaned_name text := left(btrim(coalesce(p_name, '')), 60);
  next_order integer;
  saved public.dining_tables%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if cleaned_name = '' then
    raise exception 'Table name is required' using errcode = '23514';
  end if;
  if p_seats is null or p_seats < 1 or p_seats > 99 then
    raise exception 'Seats must be between 1 and 99' using errcode = '22023';
  end if;
  if p_floor_id is null or not exists (
    select 1
    from public.floors
    where id = p_floor_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Floor was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.dining_tables
    where restaurant_id = actor.restaurant_id
      and floor_id = p_floor_id
      and active
      and lower(name) = lower(cleaned_name)
      and (p_table_id is null or id <> p_table_id)
  ) then
    raise exception 'A table with that name already exists on this floor' using errcode = '23505';
  end if;

  if p_table_id is null then
    select coalesce(pg_catalog.max(sort_order), 0) + 1 into next_order
    from public.dining_tables
    where restaurant_id = actor.restaurant_id
      and floor_id = p_floor_id;

    insert into public.dining_tables (
      restaurant_id,
      floor_id,
      name,
      seats,
      active,
      sort_order
    )
    values (
      actor.restaurant_id,
      p_floor_id,
      cleaned_name,
      p_seats,
      true,
      next_order
    )
    returning * into saved;
  else
    update public.dining_tables
    set floor_id = p_floor_id,
        name = cleaned_name,
        seats = p_seats
    where id = p_table_id
      and restaurant_id = actor.restaurant_id
    returning * into saved;

    if saved.id is null then
      raise exception 'Table was not found' using errcode = 'P0002';
    end if;
  end if;

  return saved;
end;
$$;

create or replace function app.create_tables_bulk(
  p_floor_id uuid,
  p_prefix text,
  p_count integer,
  p_start_number integer default 1,
  p_seats integer default 4
)
returns setof public.dining_tables
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  cleaned_prefix text := left(btrim(coalesce(p_prefix, '')), 20);
  base_order integer;
  i integer;
  candidate_name text;
  inserted public.dining_tables%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if cleaned_prefix = '' then
    raise exception 'Table prefix is required' using errcode = '23514';
  end if;
  if p_count is null or p_count < 1 or p_count > 100 then
    raise exception 'Count must be between 1 and 100' using errcode = '22023';
  end if;
  if p_start_number is null or p_start_number < 0 or p_start_number > 9999 then
    raise exception 'Starting number must be between 0 and 9999' using errcode = '22023';
  end if;
  if p_seats is null or p_seats < 1 or p_seats > 99 then
    raise exception 'Seats must be between 1 and 99' using errcode = '22023';
  end if;
  if p_floor_id is null or not exists (
    select 1
    from public.floors
    where id = p_floor_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Floor was not found' using errcode = 'P0002';
  end if;

  select coalesce(pg_catalog.max(sort_order), 0) into base_order
  from public.dining_tables
  where restaurant_id = actor.restaurant_id
    and floor_id = p_floor_id;

  for i in 0..(p_count - 1) loop
    candidate_name := left(cleaned_prefix || (p_start_number + i)::text, 60);
    if exists (
      select 1
      from public.dining_tables
      where restaurant_id = actor.restaurant_id
        and floor_id = p_floor_id
        and active
        and lower(name) = lower(candidate_name)
    ) then
      raise exception 'Table % already exists on this floor', candidate_name using errcode = '23505';
    end if;

    insert into public.dining_tables (
      restaurant_id,
      floor_id,
      name,
      seats,
      active,
      sort_order
    )
    values (
      actor.restaurant_id,
      p_floor_id,
      candidate_name,
      p_seats,
      true,
      base_order + i + 1
    )
    returning * into inserted;

    return next inserted;
  end loop;
end;
$$;

create or replace function app.set_table_active(
  p_table_id uuid,
  p_active boolean
)
returns public.dining_tables
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.dining_tables%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );

  select * into saved
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id;
  if saved.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  if not coalesce(p_active, false) then
    if exists (
      select 1
      from public.bills
      where table_id = saved.id
        and restaurant_id = actor.restaurant_id
        and status = 'open'
    ) then
      raise exception 'Settle or move the open bill before deactivating this table' using errcode = '23514';
    end if;

    update public.reservations
    set status = 'cancelled',
        released_at = pg_catalog.now()
    where table_id = saved.id
      and restaurant_id = actor.restaurant_id
      and status = 'active';

    update app.table_reservations
    set active = false
    where table_id = saved.id
      and active;
  end if;

  update public.dining_tables
  set active = coalesce(p_active, false)
  where id = saved.id
    and restaurant_id = actor.restaurant_id
  returning * into saved;

  perform app.refresh_table_status(saved.id);

  select * into saved
  from public.dining_tables
  where id = saved.id;

  return saved;
end;
$$;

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
  where qr_token = p_qr_token
    and active;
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
    and restaurant_id = actor.restaurant_id
    and active;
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

create or replace function app.reserve_table(
  p_table_id uuid,
  p_guest_name text,
  p_phone text,
  p_party_size integer,
  p_reserved_for timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  grace integer;
  cleaned_name text := left(btrim(coalesce(p_guest_name, '')), 80);
  digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  created public.reservations%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if cleaned_name = '' then
    raise exception 'Guest name is required' using errcode = '23514';
  end if;
  if digits !~ '^[0-9]{8,15}$' then
    raise exception 'Enter a valid phone number' using errcode = '22023';
  end if;
  if p_party_size is null or p_party_size < 1 or p_party_size > 99 then
    raise exception 'Party size must be between 1 and 99' using errcode = '22023';
  end if;
  if p_reserved_for is null then
    raise exception 'Reservation time is required' using errcode = '23514';
  end if;

  perform app.expire_stale_reservations(actor.restaurant_id);

  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
    and active;
  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.bills
    where table_id = seated.id and status = 'open'
  ) then
    raise exception 'An open bill cannot be reserved' using errcode = '23514';
  end if;

  select coalesce(reservation_grace_minutes, 15) into grace
  from public.restaurants
  where id = actor.restaurant_id;

  update public.reservations
  set status = 'cancelled',
      released_at = pg_catalog.now()
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and status = 'active';

  update app.table_reservations
  set active = false
  where table_id = seated.id and active;

  insert into public.reservations (
    restaurant_id,
    table_id,
    guest_name,
    phone,
    party_size,
    reserved_for,
    grace_minutes,
    status,
    created_by
  )
  values (
    actor.restaurant_id,
    seated.id,
    cleaned_name,
    digits,
    p_party_size,
    p_reserved_for,
    grace,
    'active',
    actor.user_id
  )
  returning * into created;

  perform app.refresh_table_status(seated.id);

  return jsonb_build_object(
    'id', created.id,
    'table_id', created.table_id,
    'guest_name', created.guest_name,
    'phone', created.phone,
    'party_size', created.party_size,
    'reserved_for', created.reserved_for,
    'grace_minutes', created.grace_minutes,
    'status', created.status
  );
end;
$$;

revoke all on function app.save_floor(uuid, text) from public;
revoke all on function app.reorder_floors(uuid[]) from public;
revoke all on function app.delete_floor(uuid) from public;
revoke all on function app.save_table(uuid, uuid, text, integer) from public;
revoke all on function app.create_tables_bulk(uuid, text, integer, integer, integer) from public;
revoke all on function app.set_table_active(uuid, boolean) from public;

grant execute on function app.save_floor(uuid, text) to authenticated, service_role;
grant execute on function app.reorder_floors(uuid[]) to authenticated, service_role;
grant execute on function app.delete_floor(uuid) to authenticated, service_role;
grant execute on function app.save_table(uuid, uuid, text, integer) to authenticated, service_role;
grant execute on function app.create_tables_bulk(uuid, text, integer, integer, integer) to authenticated, service_role;
grant execute on function app.set_table_active(uuid, boolean) to authenticated, service_role;

-- >>> 20261128220000_fix_void_stock_and_anon_revokes.sql
-- Restore stock reversal inside app.perform_bill_action (dropped when void rules were updated)
-- and revoke direct table privileges from anon/public on reservations and shift_checklist_templates.

revoke all on table public.reservations, public.shift_checklist_templates from anon, public;