-- Customer QR orders. The token picks the table. Prices stay in the billing functions.
-- A restaurant can hold those orders until staff release them to the kitchen.

alter table public.restaurants
add column approve_customer_orders boolean not null default false;

alter table public.bill_lines
add column kitchen_hold boolean not null default false,
add column customer_order_id uuid;

create table public.customer_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  bill_id uuid not null references public.bills (id),
  order_ref text not null,
  status text not null default 'accepted',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_orders_ref_unique unique (order_ref),
  constraint customer_orders_status_chk check (status in ('waiting', 'accepted'))
);

create index customer_orders_restaurant_id_idx on public.customer_orders (restaurant_id);
create index customer_orders_table_id_idx on public.customer_orders (table_id);

alter table public.bill_lines
add constraint bill_lines_customer_order_id_fkey
foreign key (customer_order_id) references public.customer_orders (id);

create table public.service_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  kind text not null,
  status text not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint service_requests_kind_chk check (kind in ('call_staff', 'request_bill')),
  constraint service_requests_status_chk check (status in ('open', 'done'))
);

create index service_requests_restaurant_id_idx on public.service_requests (restaurant_id);

create table public.bill_feedback (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  table_id uuid not null references public.dining_tables (id),
  rating integer not null,
  comment text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_feedback_bill_unique unique (bill_id),
  constraint bill_feedback_rating_chk check (rating between 1 and 5),
  constraint bill_feedback_comment_chk check (char_length(comment) <= 500)
);

create index bill_feedback_restaurant_id_idx on public.bill_feedback (restaurant_id);

create trigger customer_orders_touch_updated_at
before update on public.customer_orders
for each row execute function app.touch_updated_at();

create trigger service_requests_touch_updated_at
before update on public.service_requests
for each row execute function app.touch_updated_at();

create trigger bill_feedback_touch_updated_at
before update on public.bill_feedback
for each row execute function app.touch_updated_at();

alter table public.service_requests replica identity full;
alter table public.customer_orders replica identity full;

alter table public.customer_orders enable row level security;
alter table public.service_requests enable row level security;
alter table public.bill_feedback enable row level security;
alter table public.customer_orders force row level security;
alter table public.service_requests force row level security;
alter table public.bill_feedback force row level security;

create policy tenant_read on public.customer_orders
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.service_requests
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.bill_feedback
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

grant select on table public.customer_orders, public.service_requests, public.bill_feedback
to authenticated, service_role;
revoke all on table public.customer_orders, public.service_requests, public.bill_feedback
from anon, public;

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

create table app.customer_rate_buckets (
  bucket text primary key,
  hits integer not null,
  window_start timestamptz not null
);

revoke all on table app.customer_rate_buckets from public, anon, authenticated;

create or replace function app.consume_customer_rate(p_bucket text, p_limit integer)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_hits integer;
begin
  if p_bucket is null or char_length(p_bucket) > 160 or p_limit < 1 then
    raise exception 'Too many requests. Wait a moment and try again.'
      using errcode = '53400';
  end if;
  insert into app.customer_rate_buckets as rate (bucket, hits, window_start)
  values (p_bucket, 1, pg_catalog.now())
  on conflict (bucket) do update
  set
    hits = case
      when rate.window_start < pg_catalog.now() - interval '10 minutes' then 1
      else rate.hits + 1
    end,
    window_start = case
      when rate.window_start < pg_catalog.now() - interval '10 minutes'
        then pg_catalog.now()
      else rate.window_start
    end
  returning hits into current_hits;
  if current_hits > p_limit then
    raise exception 'Too many requests. Wait a moment and try again.'
      using errcode = '53400';
  end if;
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
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return seated;
end;
$$;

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
    restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
    item_name, variant_name, addon_snapshot, qty, unit_price_paise, tax_rate_bp,
    tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order,
    kitchen_hold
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
    (p_line->>'sort_order')::integer,
    coalesce(pg_catalog.current_setting('app.kitchen_hold', true), '') = 'on'
  );
end;
$$;

create or replace function app.capture_kot_line()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  station uuid;
  ticket uuid;
  next_no integer;
begin
  if new.kind::text <> 'item' or new.menu_item_id is null or new.kitchen_hold then
    return new;
  end if;
  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on'
    and coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on'
  then
    raise exception 'Tickets are created only with a bill' using errcode = '42501';
  end if;
  select item.station_id into station
  from public.menu_items as item
  where item.id = new.menu_item_id
    and item.restaurant_id = new.restaurant_id;
  if station is null then
    raise exception 'Item has no station' using errcode = '23502';
  end if;

  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = new.bill_id
    and kot.station_id = station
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
    insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
    values (new.restaurant_id, new.bill_id, station, next_no)
    returning id into ticket;
  end if;

  insert into public.kot_items (
    restaurant_id, kot_id, bill_line_id, station_id, status
  )
  values (new.restaurant_id, ticket, new.id, station, 'new');
  return new;
end;
$$;

create or replace function app.customer_menu(p_qr_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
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
    'variants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', variant.id,
        'name', variant.name,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', variant.id, null, variant.price_paise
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
          item.restaurant_id, 'dine_in', null, addon.id, addon.price_paise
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
    and item.active
    and item.available;

  return jsonb_build_object(
    'tableName', seated.name,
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
$$;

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
