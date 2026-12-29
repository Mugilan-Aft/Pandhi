-- AC and Non-AC rooms.
--
-- A floor ("room") is either table service (AC: tables, QR menu and
-- reservations) or counter service (Non-AC: guests sit anywhere and bills
-- carry no table). A counter room cannot hold active tables, so every table
-- action (QR ordering, reservations, open, move, merge, split, captain) is
-- limited to table rooms by the data itself. Bills record their room.

alter table public.floors
  add column service_mode text not null default 'table'
  constraint floors_service_mode_chk
  check (service_mode in ('table', 'counter'));

alter table public.bills
  add column floor_id uuid references public.floors (id);

create index bills_floor_id_idx on public.bills (floor_id);

-- A counter room has no active tables.
create or replace function app.guard_table_room()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.active and new.floor_id is not null and exists (
    select 1 from public.floors
    where id = new.floor_id and service_mode = 'counter'
  ) then
    raise exception 'Non-AC rooms have no tables. Add tables to an AC room.'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger dining_tables_room_guard
before insert or update of floor_id, active on public.dining_tables
for each row execute function app.guard_table_room();

-- A room becomes counter service only once its tables are retired.
create or replace function app.guard_room_mode()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.service_mode = 'counter'
    and old.service_mode is distinct from 'counter'
    and exists (
      select 1 from public.dining_tables
      where floor_id = new.id and active
    )
  then
    raise exception 'Deactivate this room''s tables before making it Non-AC.'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger floors_room_mode_guard
before update of service_mode on public.floors
for each row execute function app.guard_room_mode();

revoke all on function app.guard_table_room() from public;
revoke all on function app.guard_room_mode() from public;

drop function app.save_floor(uuid, text);

create or replace function app.save_floor(
  p_floor_id uuid default null,
  p_name text default null,
  p_service_mode text default null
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
  if p_service_mode is not null
    and p_service_mode not in ('table', 'counter')
  then
    raise exception 'Room type must be table or counter' using errcode = '23514';
  end if;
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

    insert into public.floors (restaurant_id, name, sort_order, service_mode)
    values (
      actor.restaurant_id,
      cleaned_name,
      next_order,
      coalesce(p_service_mode, 'table')
    )
    returning * into saved;
  else
    update public.floors
    set
      name = cleaned_name,
      service_mode = coalesce(p_service_mode, service_mode)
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

revoke all on function app.save_floor(uuid, text, text) from public;
grant execute on function app.save_floor(uuid, text, text)
  to authenticated, service_role;

drop function app.place_order(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[]
);

create or replace function app.place_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[],
  p_floor_id uuid default null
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
  room public.floors%rowtype;
  table_floor uuid;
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

  if room.service_mode = 'counter' and p_table_id is not null then
    raise exception 'Non-AC bills have no table' using errcode = '23514';
  end if;
  if p_order_type = 'dine_in'
    and p_table_id is null
    and room.service_mode is distinct from 'counter'
  then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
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
    if room.id is not null then
      previous := app.with_bill_write(
        pg_catalog.current_setting('app.bill_write', true)
      );
      update public.bills
      set floor_id = room.id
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
    floor_id,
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

revoke all on function app.place_order(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid
) from public;
grant execute on function app.place_order(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], uuid
) to authenticated, service_role;

drop function app.place_register(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text
);

create or replace function app.place_register(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[],
  p_notes text[],
  p_order_note text,
  p_floor_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  placed jsonb;
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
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
    p_floor_id
  );
  perform app.set_line_notes((placed->>'id')::uuid, p_notes, p_order_note);
  update app.discount_approvals
  set used_at = pg_catalog.now()
  where restaurant_id = actor.restaurant_id
    and caller_user_id = actor.user_id
    and used_at is null
    and rule_id = any (coalesce(p_discount_ids, '{}'::uuid[]));
  return placed;
end;
$$;

revoke all on function app.place_register(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text, uuid
) from public;
grant execute on function app.place_register(
  uuid, public.order_type, jsonb, uuid, uuid, uuid[], text[], text, uuid
) to authenticated, service_role;

notify pgrst, 'reload schema';
