create or replace function app.recall_held_order(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  held app.held_orders%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  select * into held
  from app.held_orders
  where id = p_id
    and restaurant_id = actor.restaurant_id;
  if held.id is null then
    raise exception 'Held order was not found' using errcode = 'P0002';
  end if;
  delete from app.held_orders where id = held.id;
  return jsonb_build_object(
    'id', held.id,
    'order_type', held.order_type,
    'table_id', held.table_id,
    'customer_id', held.customer_id,
    'lines', held.lines,
    'discount_ids', held.discount_ids,
    'note', held.note
  );
end;
$$;

revoke all on function app.discount_paise(uuid, bigint, public.staff_role) from public;
grant execute on function app.discount_paise(uuid, bigint, public.staff_role) to authenticated, service_role;

revoke all on function app.approve_discount(uuid, text) from public;
revoke all on function app.set_line_notes(uuid, text[], text) from public, anon, authenticated;
revoke all on function app.place_register(uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text) from public;
revoke all on function app.tender_result(bigint, bigint) from public;
revoke all on function app.payment_remainder(bigint, bigint[]) from public;
revoke all on function app.find_or_create_customer(text, text) from public;
revoke all on function app.hold_order(public.order_type, uuid, uuid, uuid, jsonb, uuid[], text) from public;
revoke all on function app.list_held_orders() from public;
revoke all on function app.recall_held_order(uuid) from public;

grant execute on function app.approve_discount(uuid, text) to authenticated, service_role;
grant execute on function app.place_register(uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text) to authenticated, service_role;
grant execute on function app.tender_result(bigint, bigint) to authenticated, service_role;
grant execute on function app.payment_remainder(bigint, bigint[]) to authenticated, service_role;
grant execute on function app.find_or_create_customer(text, text) to authenticated, service_role;
grant execute on function app.hold_order(public.order_type, uuid, uuid, uuid, jsonb, uuid[], text) to authenticated, service_role;
grant execute on function app.list_held_orders() to authenticated, service_role;
grant execute on function app.recall_held_order(uuid) to authenticated, service_role;

-- >>> 20261124140040_kitchen_kds.sql
-- Kitchen tickets. Item status is the only kitchen status stored.
-- A ticket's status and a bill's kitchen status are derived from its items.

create type public.kot_item_status as enum ('new', 'preparing', 'ready', 'served');

alter table public.stations
add column sla_amber_seconds integer not null default 300,
add column sla_red_seconds integer not null default 600,
add column invoice_prefix text;

alter table public.stations
add constraint stations_sla_chk check (
  sla_amber_seconds > 0 and sla_red_seconds > sla_amber_seconds
);

create unique index stations_invoice_prefix_unique
  on public.stations (restaurant_id, invoice_prefix)
  where invoice_prefix is not null;

alter table public.stations
add constraint stations_id_restaurant_unique unique (id, restaurant_id);

alter table public.restaurants
add column bill_by_counter boolean not null default false;

alter table public.bills
add constraint bills_id_restaurant_unique unique (id, restaurant_id);

alter table public.bill_lines
add constraint bill_lines_id_restaurant_unique unique (id, restaurant_id);

-- Sentinel station id is the restaurant or terminal series.
-- A real station id is that counter's own gapless series.
alter table public.bill_counters
add column station_id uuid not null default '00000000-0000-0000-0000-000000000000';

alter table public.bill_counters
drop constraint bill_counters_series_unique;

alter table public.bill_counters
add constraint bill_counters_series_unique
unique (restaurant_id, fy, terminal_id, station_id);

create table public.kots (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null,
  station_id uuid not null,
  kot_no integer not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint kots_id_restaurant_unique unique (id, restaurant_id),
  constraint kots_bill_same_restaurant_fkey
    foreign key (bill_id, restaurant_id)
    references public.bills (id, restaurant_id)
    on delete cascade,
  constraint kots_station_same_restaurant_fkey
    foreign key (station_id, restaurant_id)
    references public.stations (id, restaurant_id),
  constraint kots_number_chk check (kot_no > 0)
);

create index kots_restaurant_id_idx on public.kots (restaurant_id);
create index kots_restaurant_station_idx
  on public.kots (restaurant_id, station_id, created_at);

create table public.kot_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  kot_id uuid not null,
  bill_line_id uuid not null,
  station_id uuid not null,
  status public.kot_item_status not null default 'new',
  status_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint kot_items_kot_same_restaurant_fkey
    foreign key (kot_id, restaurant_id)
    references public.kots (id, restaurant_id)
    on delete cascade,
  constraint kot_items_line_same_restaurant_fkey
    foreign key (bill_line_id, restaurant_id)
    references public.bill_lines (id, restaurant_id)
    on delete cascade,
  constraint kot_items_station_same_restaurant_fkey
    foreign key (station_id, restaurant_id)
    references public.stations (id, restaurant_id)
);

create index kot_items_restaurant_id_idx on public.kot_items (restaurant_id);
create index kot_items_restaurant_station_idx
  on public.kot_items (restaurant_id, station_id, status);
create index kot_items_kot_id_idx on public.kot_items (kot_id);

create trigger kots_touch_updated_at
before update on public.kots
for each row execute function app.touch_updated_at();

create trigger kot_items_touch_updated_at
before update on public.kot_items
for each row execute function app.touch_updated_at();

create table app.kot_bumps (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  station_id uuid not null,
  kot_item_id uuid not null,
  actor_id uuid not null references auth.users (id),
  from_status public.kot_item_status not null,
  to_status public.kot_item_status not null,
  undone_at timestamptz,
  created_at timestamptz not null default now()
);

create index kot_bumps_recall_idx
  on app.kot_bumps (actor_id, station_id, created_at desc)
  where undone_at is null;

alter table app.kot_bumps enable row level security;
alter table app.kot_bumps force row level security;
revoke all on table app.kot_bumps from anon, authenticated, public, service_role;

create or replace function app.kot_status_rank(p_status public.kot_item_status)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case p_status
    when 'new' then 1
    when 'preparing' then 2
    when 'ready' then 3
    else 4
  end
$$;

create or replace function app.kot_transition_ok(
  p_from public.kot_item_status,
  p_to public.kot_item_status
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (p_from, p_to) in (
    ('new'::public.kot_item_status, 'preparing'::public.kot_item_status),
    ('preparing'::public.kot_item_status, 'ready'::public.kot_item_status),
    ('ready'::public.kot_item_status, 'served'::public.kot_item_status),
    ('preparing'::public.kot_item_status, 'new'::public.kot_item_status),
    ('ready'::public.kot_item_status, 'preparing'::public.kot_item_status),
    ('served'::public.kot_item_status, 'ready'::public.kot_item_status)
  )
$$;

create or replace function app.derive_kot_status(p_kot_id uuid)
returns public.kot_item_status
language sql
stable
security invoker
set search_path = ''
as $$
  select item.status
  from public.kot_items as item
  where item.kot_id = p_kot_id
  order by app.kot_status_rank(item.status), item.created_at
  limit 1
$$;

create or replace function app.derive_bill_kitchen_status(p_bill_id uuid)
returns public.kot_item_status
language sql
stable
security invoker
set search_path = ''
as $$
  select item.status
  from public.kot_items as item
  join public.kots as kot on kot.id = item.kot_id
  where kot.bill_id = p_bill_id
  order by app.kot_status_rank(item.status), item.created_at
  limit 1
$$;

create or replace function app.guard_kot_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.status is distinct from old.status then
    if coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on' then
      raise exception 'Ticket status changes only through the kitchen function'
        using errcode = '42501';
    end if;
    if not app.kot_transition_ok(old.status, new.status) then
      raise exception 'That status change is not allowed' using errcode = '22023';
    end if;
    new.status_at := pg_catalog.now();
  end if;
  return new;
end;
$$;

create trigger guard_kot_status
before update on public.kot_items
for each row execute function app.guard_kot_status();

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
  if new.kind::text <> 'item' or new.menu_item_id is null then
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

create trigger capture_kot_line
after insert on public.bill_lines
for each row execute function app.capture_kot_line();

create or replace function app.set_kot_item_status(
  p_item_id uuid,
  p_to public.kot_item_status
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.kot_items%rowtype;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  );
  select * into item
  from public.kot_items
  where id = p_item_id
    and restaurant_id = actor.restaurant_id
  for update;
  if item.id is null then
    raise exception 'Ticket item was not found' using errcode = 'P0002';
  end if;
  if not app.kot_transition_ok(item.status, p_to) then
    raise exception 'That status change is not allowed' using errcode = '22023';
  end if;

  previous := pg_catalog.current_setting('app.kot_write', true);
  perform set_config('app.kot_write', 'on', true);
  update public.kot_items
  set status = p_to
  where id = item.id;
  if app.kot_status_rank(p_to) > app.kot_status_rank(item.status) then
    insert into app.kot_bumps (
      restaurant_id, station_id, kot_item_id, actor_id, from_status, to_status
    )
    values (
      actor.restaurant_id, item.station_id, item.id, actor.user_id, item.status, p_to
    );
  end if;
  perform set_config('app.kot_write', coalesce(nullif(previous, ''), 'off'), true);

  return jsonb_build_object(
    'id', item.id,
    'status', p_to,
    'kot_status', app.derive_kot_status(item.kot_id),
    'bill_kitchen_status', (
      select app.derive_bill_kitchen_status(kot.bill_id)
      from public.kots as kot
      where kot.id = item.kot_id
    )
  );
exception
  when others then
    perform set_config('app.kot_write', 'off', true);
    raise;
end;
$$;

create or replace function app.bump_kot_item(p_item_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  current_status public.kot_item_status;
  next_status public.kot_item_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  );
  select status into current_status
  from public.kot_items
  where id = p_item_id
    and restaurant_id = actor.restaurant_id;
  next_status := case current_status
    when 'new' then 'preparing'::public.kot_item_status
    when 'preparing' then 'ready'::public.kot_item_status
    when 'ready' then 'served'::public.kot_item_status
    else null
  end;
  if next_status is null then
    raise exception 'That status change is not allowed' using errcode = '22023';
  end if;
  return app.set_kot_item_status(p_item_id, next_status);
end;
$$;

create or replace function app.recall_last_kot(p_station_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bump app.kot_bumps%rowtype;
  changed jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  );
  if not exists (
    select 1
    from public.stations
    where id = p_station_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Station was not found' using errcode = 'P0002';
  end if;
  select * into bump
  from app.kot_bumps
  where restaurant_id = actor.restaurant_id
    and station_id = p_station_id
    and actor_id = actor.user_id
    and undone_at is null
  order by created_at desc
  limit 1
  for update;
  if bump.id is null then
    raise exception 'Nothing to recall' using errcode = 'P0002';
  end if;
  changed := app.set_kot_item_status(bump.kot_item_id, bump.from_status);
  update app.kot_bumps
  set undone_at = pg_catalog.now()
  where id = bump.id;
  return changed;
end;
$$;

drop function app.allocate_bill_no(uuid, uuid, timestamptz);

create or replace function app.allocate_bill_no(
  p_restaurant_id uuid,
  p_terminal_id uuid,
  p_at timestamptz,
  p_station_id uuid default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant public.restaurants%rowtype;
  series_terminal uuid;
  series_station uuid := '00000000-0000-0000-0000-000000000000';
  prefix text;
  year_label text;
  next_number bigint;
  previous text;
begin
  select * into restaurant
  from public.restaurants
  where id = p_restaurant_id;
  if restaurant.id is null then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;

  if p_station_id is not null then
    select station.invoice_prefix into prefix
    from public.stations as station
    where station.id = p_station_id
      and station.restaurant_id = p_restaurant_id;
    if not found then
      raise exception 'Station was not found' using errcode = 'P0002';
    end if;
    series_station := p_station_id;
    series_terminal := '00000000-0000-0000-0000-000000000000';
    prefix := coalesce(nullif(btrim(prefix), ''), btrim(restaurant.invoice_prefix));
  else
    if restaurant.bill_series = 'terminal' then
      if p_terminal_id is null then
        raise exception 'A terminal is required for this bill series' using errcode = '23502';
      end if;
      if not exists (
        select 1
        from public.terminals
        where id = p_terminal_id
          and restaurant_id = p_restaurant_id
      ) then
        raise exception 'Terminal was not found' using errcode = 'P0002';
      end if;
      series_terminal := p_terminal_id;
    else
      series_terminal := '00000000-0000-0000-0000-000000000000';
    end if;
    prefix := btrim(restaurant.invoice_prefix);
  end if;

  year_label := app.financial_year(p_at, restaurant.timezone);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_counters as counter (
    restaurant_id, fy, terminal_id, station_id, last_number
  )
  values (p_restaurant_id, year_label, series_terminal, series_station, 0)
  on conflict (restaurant_id, fy, terminal_id, station_id) do nothing;

  select counter.last_number into next_number
  from public.bill_counters as counter
  where counter.restaurant_id = p_restaurant_id
    and counter.fy = year_label
    and counter.terminal_id = series_terminal
    and counter.station_id = series_station
  for update;

  next_number := next_number + 1;
  update public.bill_counters as counter
  set last_number = next_number
  where counter.restaurant_id = p_restaurant_id
    and counter.fy = year_label
    and counter.terminal_id = series_terminal
    and counter.station_id = series_station;
  perform app.restore_bill_write(previous);

  if prefix is null or prefix = '' then
    raise exception 'Invoice prefix is required' using errcode = '23514';
  end if;
  return prefix
    || '/'
    || year_label
    || '/'
    || pg_catalog.lpad(next_number::text, 6, '0');
end;
$$;

create or replace function app.place_counter_order(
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
  snaps jsonb;
  station public.stations%rowtype;
  subset jsonb;
  composed jsonb;
  line jsonb;
  bill_id uuid;
  bill_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
  bills jsonb := '[]'::jsonb;
  first_bill jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if not exists (
    select 1
    from public.restaurants
    where id = actor.restaurant_id
      and bill_by_counter
  ) then
    return null;
  end if;
  if p_order_type = 'dine_in' and p_table_id is null then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;

  snaps := app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines);
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  for station in
    select distinct on (item.station_id) station_row.*
    from jsonb_array_elements(snaps) as snap (line)
    join public.menu_items as item
      on item.id = (snap.line->>'menu_item_id')::uuid
    join public.stations as station_row on station_row.id = item.station_id
    order by item.station_id, station_row.name
  loop
    select coalesce(jsonb_agg(snap.line), '[]'::jsonb) into subset
    from jsonb_array_elements(snaps) as snap (line)
    join public.menu_items as item
      on item.id = (snap.line->>'menu_item_id')::uuid
    where item.station_id = station.id;

    composed := app.compose_bill(
      actor.restaurant_id, actor.role, subset, p_discount_ids
    );
    bill_no := app.allocate_bill_no(
      actor.restaurant_id, p_terminal_id, opened_at, station.id
    );
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
      subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
      terminal_id, business_date, discount_rule_ids, created_by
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
        'station_id', station.id,
        'total_paise', (composed->>'total_paise')::bigint
      )
    );

    bills := bills || jsonb_build_array(jsonb_build_object(
      'id', bill_id,
      'bill_no', bill_no,
      'station_id', station.id,
      'status', 'open',
      'total_paise', (composed->>'total_paise')::bigint
    ));
    if first_bill is null then
      first_bill := jsonb_build_object(
        'id', bill_id,
        'bill_no', bill_no,
        'status', 'open',
        'subtotal_paise', (composed->>'subtotal_paise')::bigint,
        'discount_paise', (composed->>'discount_paise')::bigint,
        'tax_breakup', composed->'tax_breakup',
        'round_off_paise', (composed->>'round_off_paise')::bigint,
        'total_paise', (composed->>'total_paise')::bigint
      );
    end if;
  end loop;

  perform app.restore_bill_write(previous);
  if first_bill is null then
    raise exception 'Check the items and try again' using errcode = '22023';
  end if;
  return first_bill || jsonb_build_object('bills', bills);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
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
  split_bills jsonb;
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

  split_bills := app.place_counter_order(
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids
  );
  if split_bills is not null then
    return split_bills;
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

create or replace view public.kot_board
with (security_invoker = true) as
select
  item.id as item_id,
  item.restaurant_id,
  item.kot_id,
  item.bill_line_id,
  item.station_id,
  item.status,
  item.created_at,
  item.status_at,
  kot.kot_no,
  kot.bill_id,
  kot.created_at as kot_created_at,
  app.derive_kot_status(kot.id) as kot_status,
  app.derive_bill_kitchen_status(kot.bill_id) as bill_kitchen_status
from public.kot_items as item
join public.kots as kot on kot.id = item.kot_id;

alter table public.kots enable row level security;
alter table public.kot_items enable row level security;
alter table public.kots force row level security;
alter table public.kot_items force row level security;

create policy tenant_read on public.kots
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  ))
);

create policy tenant_read on public.kot_items
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  ))
);

grant select on table public.kots, public.kot_items, public.kot_board
to authenticated, service_role;

revoke all on table public.kots, public.kot_items, public.kot_board
from anon, public;

revoke all on function app.kot_status_rank(public.kot_item_status) from public;
revoke all on function app.kot_transition_ok(public.kot_item_status, public.kot_item_status) from public;
revoke all on function app.derive_kot_status(uuid) from public;
revoke all on function app.derive_bill_kitchen_status(uuid) from public;
revoke all on function app.guard_kot_status() from public;
revoke all on function app.capture_kot_line() from public;
revoke all on function app.set_kot_item_status(uuid, public.kot_item_status) from public;
revoke all on function app.bump_kot_item(uuid) from public;
revoke all on function app.recall_last_kot(uuid) from public;
revoke all on function app.allocate_bill_no(uuid, uuid, timestamptz, uuid) from public;
revoke all on function app.place_counter_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) from public;
revoke all on function app.place_order(uuid, public.order_type, jsonb, uuid, uuid, uuid[]) from public;

grant execute on function app.kot_status_rank(public.kot_item_status) to authenticated, service_role;
grant execute on function app.derive_kot_status(uuid) to authenticated, service_role;
grant execute on function app.derive_bill_kitchen_status(uuid) to authenticated, service_role;
grant execute on function app.set_kot_item_status(uuid, public.kot_item_status) to authenticated, service_role;
grant execute on function app.bump_kot_item(uuid) to authenticated, service_role;