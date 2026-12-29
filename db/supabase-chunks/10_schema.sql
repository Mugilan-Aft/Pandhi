create or replace function app.customer_order_view(p_order public.customer_orders)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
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
$$;

create or replace function app.place_customer_order(
  p_qr_token text,
  p_lines jsonb,
  p_ip text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  owner_id uuid;
  composed jsonb;
  line jsonb;
  bill_id uuid;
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
  composed := app.compose_bill(
    seated.restaurant_id,
    'cashier'::public.staff_role,
    app.snapshot_lines(seated.restaurant_id, 'dine_in', p_lines),
    '{}'::uuid[]
  );
  zone := restaurant.timezone;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(seated.restaurant_id, null, opened_at, null);
  hold := restaurant.approve_customer_orders;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  perform set_config('app.kitchen_hold', case when hold then 'on' else 'off' end, true);
  insert into public.bills (
    restaurant_id, bill_no, fy, order_type, table_id, status,
    subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
    business_date, discount_rule_ids, created_by
  )
  values (
    seated.restaurant_id, bill_no, year_label, 'dine_in', seated.id, 'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    (opened_at at time zone zone)::date,
    '{}'::uuid[],
    owner_id
  )
  returning id into bill_id;
  insert into public.customer_orders (
    restaurant_id, table_id, bill_id, order_ref, status
  )
  values (
    seated.restaurant_id,
    seated.id,
    bill_id,
    pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    case when hold then 'waiting' else 'accepted' end
  )
  returning * into order_row;
  for line in select value from jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(seated.restaurant_id, bill_id, line);
  end loop;
  update public.bill_lines
  set customer_order_id = order_row.id
  where bill_id = bill_id
    and customer_order_id is null;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, after, reason
  )
  values (
    seated.restaurant_id,
    bill_id,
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
  perform app.restore_bill_write(previous);
  return app.customer_order_view(order_row);
exception
  when others then
    perform set_config('app.kitchen_hold', 'off', true);
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.customer_order_status(
  p_qr_token text,
  p_order_ref text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  order_row public.customer_orders%rowtype;
begin
  seated := app.customer_table(p_qr_token);
  perform app.consume_customer_rate('status-token:' || p_qr_token, 200);
  if p_order_ref is null or p_order_ref !~ '^[0-9a-f]{32}$' then
    return null;
  end if;
  select * into order_row
  from public.customer_orders
  where order_ref = p_order_ref
    and table_id = seated.id
    and restaurant_id = seated.restaurant_id;
  if order_row.id is null then
    return null;
  end if;
  return app.customer_order_view(order_row);
end;
$$;

create or replace function app.customer_service_request(
  p_qr_token text,
  p_kind text,
  p_ip text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
begin
  if p_kind not in ('call_staff', 'request_bill') then
    raise exception 'That request is not recognised' using errcode = '22023';
  end if;
  seated := app.customer_table(p_qr_token);
  perform app.consume_customer_rate('service-token:' || p_qr_token, 6);
  perform app.consume_customer_rate('service-ip:' || left(coalesce(p_ip, 'local'), 64), 20);
  insert into public.service_requests (restaurant_id, table_id, kind)
  values (seated.restaurant_id, seated.id, p_kind);
  if p_kind = 'request_bill' then
    perform app.request_bill(p_qr_token);
  end if;
  return jsonb_build_object('ok', true, 'kind', p_kind);
end;
$$;

create or replace function app.customer_feedback(
  p_qr_token text,
  p_order_ref text,
  p_rating integer,
  p_comment text,
  p_ip text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  order_row public.customer_orders%rowtype;
  bill public.bills%rowtype;
  note text := left(btrim(coalesce(p_comment, '')), 500);
begin
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    raise exception 'Choose a rating from 1 to 5' using errcode = '23514';
  end if;
  seated := app.customer_table(p_qr_token);
  perform app.consume_customer_rate('feedback-token:' || p_qr_token, 5);
  perform app.consume_customer_rate('feedback-ip:' || left(coalesce(p_ip, 'local'), 64), 10);
  select * into order_row
  from public.customer_orders
  where order_ref = p_order_ref
    and table_id = seated.id
    and restaurant_id = seated.restaurant_id;
  if order_row.id is null then
    raise exception 'This order was not found' using errcode = 'P0002';
  end if;
  select * into bill from public.bills where id = order_row.bill_id;
  if bill.status <> 'settled' then
    raise exception 'You can rate this order after it is paid' using errcode = '42501';
  end if;
  insert into public.bill_feedback (
    restaurant_id, bill_id, table_id, rating, comment
  )
  values (seated.restaurant_id, bill.id, seated.id, p_rating, note);
  if p_rating <= 2 then
    perform app.raise_bill_notice(
      seated.restaurant_id,
      bill.id,
      'low_rating',
      'Low rating',
      seated.name || ' rated ' || p_rating::text || '. ' || note,
      bill.total_paise
    );
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.release_held_lines(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  held public.bill_lines%rowtype;
  station uuid;
  ticket uuid;
  next_no integer;
  previous text;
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
    select kot.id into ticket
    from public.kots as kot
    where kot.bill_id = held.bill_id
      and kot.station_id = station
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
      insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
      values (held.restaurant_id, held.bill_id, station, next_no)
      returning id into ticket;
    end if;
    insert into public.kot_items (
      restaurant_id, kot_id, bill_line_id, station_id, status
    )
    values (held.restaurant_id, ticket, held.id, station, 'new');
    update public.bill_lines set kitchen_hold = false where id = held.id;
  end loop;
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.accept_customer_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  order_row public.customer_orders%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  select * into order_row
  from public.customer_orders
  where id = p_order_id
    and restaurant_id = actor.restaurant_id
  for update;
  if order_row.id is null or order_row.status <> 'waiting' then
    raise exception 'That order is not waiting' using errcode = 'P0002';
  end if;
  perform app.release_held_lines(order_row.id);
  update public.customer_orders set status = 'accepted' where id = order_row.id;
  return jsonb_build_object('id', order_row.id, 'status', 'accepted');
end;
$$;

create or replace function app.complete_service_request(p_id uuid)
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
  update public.service_requests
  set status = 'done'
  where id = p_id
    and restaurant_id = actor.restaurant_id
    and status = 'open';
  if not found then
    raise exception 'That request is not open' using errcode = 'P0002';
  end if;
  return jsonb_build_object('id', p_id, 'status', 'done');
end;
$$;

revoke all on function app.consume_customer_rate(text, integer) from public, anon, authenticated, service_role;
revoke all on function app.customer_table(text) from public, anon, authenticated, service_role;
revoke all on function app.customer_order_view(public.customer_orders) from public, anon, authenticated, service_role;
revoke all on function app.release_held_lines(uuid) from public, anon, authenticated, service_role;
revoke all on function app.customer_menu(text) from public;
revoke all on function app.place_customer_order(text, jsonb, text) from public;
revoke all on function app.customer_order_status(text, text) from public;
revoke all on function app.customer_service_request(text, text, text) from public;
revoke all on function app.customer_feedback(text, text, integer, text, text) from public;
revoke all on function app.accept_customer_order(uuid) from public;
revoke all on function app.complete_service_request(uuid) from public;

grant execute on function app.customer_menu(text) to service_role;
grant execute on function app.place_customer_order(text, jsonb, text) to service_role;
grant execute on function app.customer_order_status(text, text) to service_role;
grant execute on function app.customer_service_request(text, text, text) to service_role;
grant execute on function app.customer_feedback(text, text, integer, text, text) to service_role;
grant execute on function app.accept_customer_order(uuid) to authenticated, service_role;
grant execute on function app.complete_service_request(uuid) to authenticated, service_role;

insert into public.service_requests (id, restaurant_id, table_id, kind)
select
  seed.id,
  dining.restaurant_id,
  dining.id,
  'call_staff'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e201'::uuid,
      'harbour-table-1'
    ),
    (
      '22222222-2222-4222-8222-22222222e201'::uuid,
      'test-table-1'
    )
) as seed (id, token)
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

insert into public.customer_orders (
  id, restaurant_id, table_id, bill_id, order_ref, status
)
select
  seed.id,
  bill.restaurant_id,
  dining.id,
  bill.id,
  seed.order_ref,
  'accepted'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e211'::uuid,
      '11111111-1111-4111-8111-11111111d001'::uuid,
      'harbour-table-1',
      'seedharbourorder0000000000000001'
    ),
    (
      '22222222-2222-4222-8222-22222222e211'::uuid,
      '22222222-2222-4222-8222-22222222d001'::uuid,
      'test-table-1',
      'seedtestorder00000000000000000001'
    )
) as seed (id, bill_id, token, order_ref)
join public.bills as bill on bill.id = seed.bill_id
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

insert into public.bill_feedback (
  id, restaurant_id, bill_id, table_id, rating, comment
)
select
  seed.id,
  bill.restaurant_id,
  bill.id,
  dining.id,
  5,
  'Seed visit'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e221'::uuid,
      '11111111-1111-4111-8111-11111111d001'::uuid,
      'harbour-table-1'
    ),
    (
      '22222222-2222-4222-8222-22222222e221'::uuid,
      '22222222-2222-4222-8222-22222222d001'::uuid,
      'test-table-1'
    )
) as seed (id, bill_id, token)
join public.bills as bill on bill.id = seed.bill_id
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

notify pgrst, 'reload schema';

-- >>> 20261124194445_fix_customer_order_line_link.sql
-- The first customer-order function compared bill_id to itself, so the lines
-- were never linked and Postgres treated the name as ambiguous.

create or replace function app.place_customer_order(
  p_qr_token text,
  p_lines jsonb,
  p_ip text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  owner_id uuid;
  composed jsonb;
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
  composed := app.compose_bill(
    seated.restaurant_id,
    'cashier'::public.staff_role,
    app.snapshot_lines(seated.restaurant_id, 'dine_in', p_lines),
    '{}'::uuid[]
  );
  zone := restaurant.timezone;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(seated.restaurant_id, null, opened_at, null);
  hold := restaurant.approve_customer_orders;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  perform set_config('app.kitchen_hold', case when hold then 'on' else 'off' end, true);
  insert into public.bills (
    restaurant_id, bill_no, fy, order_type, table_id, status,
    subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
    business_date, discount_rule_ids, created_by
  )
  values (
    seated.restaurant_id, bill_no, year_label, 'dine_in', seated.id, 'open',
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
  perform app.restore_bill_write(previous);
  return app.customer_order_view(order_row);
exception
  when others then
    perform set_config('app.kitchen_hold', 'off', true);
    perform app.restore_bill_write('off');
    raise;
end;
$$;

-- >>> 20261124195634_customer_rate_rls.sql
-- Rate counters are written only by app.consume_customer_rate.
-- No client policy: anon and authenticated cannot read or change them.

alter table app.customer_rate_buckets enable row level security;
alter table app.customer_rate_buckets force row level security;

revoke all on table app.customer_rate_buckets from public, anon, authenticated;

-- >>> 20261124200550_inventory_ledger.sql
-- Inventory ledger. On-hand is the sum of stock_movements. Billing functions
-- write the rows; a retry hits the unique key and inserts nothing.

alter table public.restaurants
  add column stock_deduct_on text not null default 'settle',
  add column wastage_approval_paise bigint not null default 50000,
  add constraint restaurants_stock_deduct_chk check (stock_deduct_on in ('settle', 'kot')),
  add constraint restaurants_wastage_approval_chk check (wastage_approval_paise >= 0);

create table public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  item_type text not null default 'raw',
  base_unit text not null,
  purchase_unit text not null default 'unit',
  conversion_factor numeric(18, 6) not null default 1,
  avg_cost_paise bigint not null default 0,
  min_level numeric(18, 6) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint inventory_items_name_chk check (btrim(name) <> ''),
  constraint inventory_items_type_chk check (
    item_type in ('raw', 'semi_finished', 'finished', 'packaged')
  ),
  constraint inventory_items_units_chk check (
    btrim(base_unit) <> '' and btrim(purchase_unit) <> ''
  ),
  constraint inventory_items_conversion_chk check (conversion_factor > 0),
  constraint inventory_items_cost_chk check (avg_cost_paise >= 0),
  constraint inventory_items_min_chk check (min_level >= 0)
);

create index inventory_items_restaurant_id_idx on public.inventory_items (restaurant_id);

create trigger inventory_items_touch_updated_at
before update on public.inventory_items
for each row execute function app.touch_updated_at();

create table public.recipes (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  menu_item_id uuid references public.menu_items (id) on delete cascade,
  variant_id uuid references public.menu_item_variants (id) on delete cascade,
  addon_id uuid references public.addons (id) on delete cascade,
  inventory_item_id uuid references public.inventory_items (id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipes_one_target_chk check (
    pg_catalog.num_nonnulls(menu_item_id, variant_id, addon_id, inventory_item_id) = 1
  )
);

create index recipes_restaurant_id_idx on public.recipes (restaurant_id);
create unique index recipes_variant_uidx
  on public.recipes (restaurant_id, variant_id)
  where variant_id is not null;
create unique index recipes_item_uidx
  on public.recipes (restaurant_id, menu_item_id)
  where menu_item_id is not null;
create unique index recipes_addon_uidx
  on public.recipes (restaurant_id, addon_id)
  where addon_id is not null;
create unique index recipes_production_uidx
  on public.recipes (restaurant_id, inventory_item_id)
  where inventory_item_id is not null;

create trigger recipes_touch_updated_at
before update on public.recipes
for each row execute function app.touch_updated_at();

create table public.recipe_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  recipe_id uuid not null references public.recipes (id) on delete cascade,
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  wastage_bp integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipe_lines_qty_chk check (qty_base > 0),
  constraint recipe_lines_wastage_chk check (wastage_bp >= 0 and wastage_bp < 10000),
  unique (recipe_id, item_id)
);

create index recipe_lines_restaurant_id_idx on public.recipe_lines (restaurant_id);
create index recipe_lines_item_id_idx on public.recipe_lines (item_id);

create trigger recipe_lines_touch_updated_at
before update on public.recipe_lines
for each row execute function app.touch_updated_at();

create table public.recipe_outputs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  recipe_id uuid not null references public.recipes (id) on delete cascade,
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint recipe_outputs_qty_chk check (qty_base > 0),
  unique (recipe_id, item_id)
);

create index recipe_outputs_restaurant_id_idx on public.recipe_outputs (restaurant_id);

create trigger recipe_outputs_touch_updated_at
before update on public.recipe_outputs
for each row execute function app.touch_updated_at();

create table public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  movement_type text not null,
  qty numeric(18, 6) not null,
  bill_line_id uuid references public.bill_lines (id),
  reason text,
  created_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  constraint stock_movements_type_chk check (
    movement_type in (
      'sale', 'void', 'return', 'purchase', 'adjustment', 'count',
      'wastage', 'production_consume', 'production_output', 'byproduct'
    )
  ),
  constraint stock_movements_qty_chk check (qty <> 0),
  constraint stock_movements_line_item_type_key unique (bill_line_id, item_id, movement_type)
);

create index stock_movements_restaurant_id_idx on public.stock_movements (restaurant_id);
create index stock_movements_item_id_idx on public.stock_movements (item_id);
create index stock_movements_bill_line_id_idx on public.stock_movements (bill_line_id);

comment on table public.stock_movements is
  'Append-only stock ledger. On-hand is the sum of qty.';

create table public.stock_counts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  system_qty numeric(18, 6) not null,
  counted_qty numeric(18, 6) not null,
  variance_qty numeric(18, 6) not null,
  note text,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now()
);

create index stock_counts_restaurant_id_idx on public.stock_counts (restaurant_id);

create table public.stock_wastage (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  reason text not null,
  note text,
  photo_path text,
  cost_paise bigint not null,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  constraint stock_wastage_qty_chk check (qty_base > 0),
  constraint stock_wastage_reason_chk check (
    reason in ('spoilage', 'spillage', 'expired', 'staff_meal')
  ),
  constraint stock_wastage_cost_chk check (cost_paise >= 0)
);

create index stock_wastage_restaurant_id_idx on public.stock_wastage (restaurant_id);

create table public.wastage_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  item_id uuid not null references public.inventory_items (id),
  qty_base numeric(18, 6) not null,
  reason text not null,
  note text,
  photo_path text,
  cost_paise bigint not null,
  status text not null default 'pending',
  requested_by uuid not null references auth.users (id),
  approved_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wastage_requests_qty_chk check (qty_base > 0),
  constraint wastage_requests_reason_chk check (
    reason in ('spoilage', 'spillage', 'expired', 'staff_meal')
  ),
  constraint wastage_requests_cost_chk check (cost_paise >= 0),
  constraint wastage_requests_status_chk check (status in ('pending', 'approved'))
);

create index wastage_requests_restaurant_id_idx on public.wastage_requests (restaurant_id);

create trigger wastage_requests_touch_updated_at
before update on public.wastage_requests
for each row execute function app.touch_updated_at();

create view public.inventory_on_hand
with (security_invoker = true) as
select
  item.restaurant_id,
  item.id as item_id,
  coalesce(sum(movement.qty), 0) as on_hand
from public.inventory_items as item
left join public.stock_movements as movement on movement.item_id = item.id
group by item.restaurant_id, item.id;

alter table public.inventory_items enable row level security;
alter table public.recipes enable row level security;
alter table public.recipe_lines enable row level security;
alter table public.recipe_outputs enable row level security;
alter table public.stock_movements enable row level security;
alter table public.stock_counts enable row level security;
alter table public.stock_wastage enable row level security;
alter table public.wastage_requests enable row level security;

alter table public.inventory_items force row level security;
alter table public.recipes force row level security;
alter table public.recipe_lines force row level security;
alter table public.recipe_outputs force row level security;
alter table public.stock_movements force row level security;
alter table public.stock_counts force row level security;
alter table public.stock_wastage force row level security;
alter table public.wastage_requests force row level security;

create policy tenant_read on public.inventory_items
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.recipes
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.recipe_lines
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);