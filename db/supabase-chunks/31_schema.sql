create or replace function app.loyalty_redemption_quote(
  p_customer_id uuid,
  p_bill_total_paise bigint
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.customers%rowtype;
  program public.loyalty_programs%rowtype;
  available_points integer;
  redeem_points integer := 0;
  redemption_paise bigint := 0;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_bill_total_paise is null or p_bill_total_paise < 0 then
    raise exception 'Bill total is not valid' using errcode = '23514';
  end if;
  select * into person
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  if person.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if person.phone_verified_until is null
    or person.phone_verified_until <= pg_catalog.now()
  then
    raise exception 'Verify the phone before redeeming points'
      using errcode = '42501';
  end if;
  select * into program
  from public.loyalty_programs
  where restaurant_id = actor.restaurant_id
    and active;
  available_points := app.loyalty_balance(person.id);
  if program.id is not null and available_points > 0 then
    redeem_points := least(
      available_points,
      (p_bill_total_paise / program.redeem_value_paise)::integer
    );
    redemption_paise := redeem_points * program.redeem_value_paise;
  end if;
  return jsonb_build_object(
    'points', redeem_points,
    'amountPaise', redemption_paise,
    'duePaise', p_bill_total_paise - redemption_paise
  );
end;
$$;

create or replace function app.attach_customer_to_open_bill(
  p_bill_id uuid,
  p_customer_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if not exists (
    select 1
    from public.customers as person
    where person.id = p_customer_id
      and person.restaurant_id = actor.restaurant_id
      and person.deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null or bill.status <> 'open' then
    raise exception 'Only an open bill can be linked to a customer'
      using errcode = '42501';
  end if;
  previous := app.with_bill_write(
    pg_catalog.current_setting('app.bill_write', true)
  );
  update public.bills
  set customer_id = p_customer_id
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'customer_attached',
    jsonb_build_object('customer_id', bill.customer_id),
    jsonb_build_object('customer_id', p_customer_id)
  );
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.daily_upi_confirmation_summary(
  p_from date,
  p_to date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  flagged_count integer;
  flagged_amount bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Choose a valid business date range'
      using errcode = '23514';
  end if;
  select count(*)::integer, coalesce(sum(payment.amount_paise), 0)
  into flagged_count, flagged_amount
  from public.payments as payment
  join public.bills as bill on bill.id = payment.bill_id
  where payment.restaurant_id = actor.restaurant_id
    and payment.confirmed_without_utr
    and payment.status = 'captured'
    and bill.status = 'settled'
    and bill.business_date between p_from and p_to;
  return jsonb_build_object(
    'count', flagged_count,
    'amountPaise', flagged_amount
  );
end;
$$;

revoke all on function app.get_upi_confirmation_setting() from public;
revoke all on function app.save_upi_confirmation_setting(boolean) from public;
revoke all on function app.loyalty_redemption_quote(uuid, bigint) from public;
revoke all on function app.attach_customer_to_open_bill(uuid, uuid) from public;
revoke all on function app.daily_upi_confirmation_summary(date, date) from public;

grant execute on function app.get_upi_confirmation_setting()
  to authenticated, service_role;
grant execute on function app.save_upi_confirmation_setting(boolean)
  to authenticated, service_role;
grant execute on function app.loyalty_redemption_quote(uuid, bigint)
  to authenticated, service_role;
grant execute on function app.attach_customer_to_open_bill(uuid, uuid)
  to authenticated, service_role;
grant execute on function app.daily_upi_confirmation_summary(date, date)
  to authenticated, service_role;

-- >>> 20261201120000_restaurant_profile_and_receipt.sql
-- Restaurant profile fields for the printed bill, an owner-only save, and the
-- receipt detail the bill template prints. Nothing here changes how bills are
-- priced or stored.

alter table public.restaurants
  add column phone text,
  add column bill_footer text;

-- Owner edits the details printed on every bill.
create or replace function app.save_restaurant_profile(
  p_name text,
  p_legal_name text,
  p_address text,
  p_phone text,
  p_gstin text,
  p_fssai text,
  p_bill_footer text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_name text := nullif(btrim(coalesce(p_name, '')), '');
  clean_legal text := nullif(btrim(coalesce(p_legal_name, '')), '');
  clean_address text := nullif(btrim(coalesce(p_address, '')), '');
  clean_phone text := nullif(btrim(coalesce(p_phone, '')), '');
  clean_gstin text := nullif(upper(regexp_replace(coalesce(p_gstin, ''), '\s', '', 'g')), '');
  clean_fssai text := nullif(regexp_replace(coalesce(p_fssai, ''), '\s', '', 'g'), '');
  clean_footer text := nullif(btrim(coalesce(p_bill_footer, '')), '');
  saved public.restaurants%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if clean_name is null or char_length(clean_name) > 80 then
    raise exception 'Enter the restaurant name (up to 80 characters)'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_legal, '')) > 120 then
    raise exception 'The legal name is too long' using errcode = '23514';
  end if;
  if char_length(coalesce(clean_address, '')) > 240 then
    raise exception 'The address is too long' using errcode = '23514';
  end if;
  if clean_phone is not null and clean_phone !~ '^\+?[0-9][0-9 -]{5,18}[0-9]$' then
    raise exception 'Enter a valid phone number' using errcode = '23514';
  end if;
  -- 2-digit state code, 10-character PAN, entity number, Z, check character.
  if clean_gstin is not null
    and clean_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'
  then
    raise exception 'Enter a valid 15-character GSTIN' using errcode = '23514';
  end if;
  if clean_fssai is not null and clean_fssai !~ '^[0-9]{14}$' then
    raise exception 'Enter a valid 14-digit FSSAI licence number'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_footer, '')) > 160 then
    raise exception 'The bill footer is too long' using errcode = '23514';
  end if;

  update public.restaurants
  set
    name = clean_name,
    legal_name = clean_legal,
    address = clean_address,
    phone = clean_phone,
    gstin = clean_gstin,
    fssai_no = clean_fssai,
    bill_footer = clean_footer
  where id = actor.restaurant_id
  returning * into saved;

  return jsonb_build_object(
    'name', saved.name,
    'legal_name', saved.legal_name,
    'address', saved.address,
    'phone', saved.phone,
    'gstin', saved.gstin,
    'fssai', saved.fssai_no,
    'bill_footer', saved.bill_footer
  );
end;
$$;

-- What the printed bill needs beyond the stored totals: when it was settled,
-- who settled it, the customer, and each item line before tax. The pre-tax
-- amount is the stored line total less its tax plus its discount share, so the
-- item amounts add up to the bill subtotal.
create or replace function app.bill_receipt_detail(p_bill_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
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

  return jsonb_build_object(
    'settled_at', (
      select max(event.at)
      from public.bill_events as event
      where event.bill_id = bill.id
        and event.restaurant_id = bill.restaurant_id
        and event.action = 'settled'
    ),
    'cashier_name', (
      select person.display_name
      from public.staff as person
      where person.restaurant_id = bill.restaurant_id
        and person.user_id = coalesce(bill.settled_by, bill.created_by)
      limit 1
    ),
    'customer_name', (
      select customer.name
      from public.customers as customer
      where customer.id = bill.customer_id
        and customer.restaurant_id = bill.restaurant_id
    ),
    'customer_phone', (
      select customer.phone
      from public.customers as customer
      where customer.id = bill.customer_id
        and customer.restaurant_id = bill.restaurant_id
    ),
    'lines', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'item_name', line.item_name,
          'variant_name', line.variant_name,
          'addons', coalesce((
            select jsonb_agg(addon->>'name')
            from jsonb_array_elements(line.addon_snapshot) as addon
            where addon ? 'name'
          ), '[]'::jsonb),
          'note', line.note,
          'qty', line.qty,
          'tax_rate_bp', line.tax_rate_bp,
          'amount_paise',
            line.line_total_paise - line.tax_paise + line.line_discount_paise,
          'rate_paise', app.round_div(
            line.line_total_paise - line.tax_paise + line.line_discount_paise,
            greatest(line.qty, 1)
          )
        )
        order by line.sort_order
      )
      from public.bill_lines as line
      where line.bill_id = bill.id
        and line.restaurant_id = bill.restaurant_id
        and line.kind = 'item'
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text) from public;
revoke all on function app.bill_receipt_detail(uuid) from public;
revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text) from anon;
revoke all on function app.bill_receipt_detail(uuid) from anon;

grant execute on function app.save_restaurant_profile(text, text, text, text, text, text, text)
  to authenticated, service_role;
grant execute on function app.bill_receipt_detail(uuid)
  to authenticated, service_role;

-- >>> 20261202100000_menu_single_price.sql
-- One price per menu item.
--
-- Variants stay as the hidden storage row that bill lines, price lists,
-- channel prices and recipes already reference, so settled bills keep their
-- links. Each item keeps exactly one active variant. Extra variants become
-- items of their own; the old rows are deactivated, never deleted.

-- 1. Keep the first active variant of each item (sort order, then age).
--    Every other active variant becomes its own item, named after the
--    variant, with the same category, station, tax and photo, its price and
--    its per-order-type prices. The old variant is deactivated, so settled
--    bills keep pointing at it.
do $$
declare
  extra record;
  new_item uuid;
  new_variant uuid;
begin
  for extra in
    with ranked as (
      select
        variant.*,
        row_number() over (
          partition by variant.item_id
          order by variant.sort_order, variant.created_at, variant.id
        ) as position
      from public.menu_item_variants as variant
      where variant.active
    )
    select
      ranked.id as variant_id,
      ranked.name as variant_name,
      ranked.price_paise,
      item.*
    from ranked
    join public.menu_items as item on item.id = ranked.item_id
    where ranked.position > 1
  loop
    insert into public.menu_items (
      restaurant_id,
      category_id,
      station_id,
      name,
      diet,
      hsn_code,
      tax_rate_bp,
      tax_inclusive,
      image_path,
      active,
      available
    )
    values (
      extra.restaurant_id,
      extra.category_id,
      extra.station_id,
      extra.variant_name,
      extra.diet,
      extra.hsn_code,
      extra.tax_rate_bp,
      extra.tax_inclusive,
      extra.image_path,
      extra.active,
      extra.available
    )
    returning id into new_item;

    update public.menu_item_variants
    set active = false
    where id = extra.variant_id;

    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise
    )
    values (extra.restaurant_id, new_item, 'Regular', extra.price_paise)
    returning id into new_variant;

    insert into public.price_list_items (
      restaurant_id, price_list_id, variant_id, price_paise
    )
    select restaurant_id, price_list_id, new_variant, price_paise
    from public.price_list_items
    where variant_id = extra.variant_id;

    raise notice 'Variant "%" of "%" is now its own item at % paise.',
      extra.variant_name, extra.name, extra.price_paise;
  end loop;
end;
$$;

-- 2. An item can hold only one active variant from now on.
create unique index menu_item_variants_one_active_idx
  on public.menu_item_variants (item_id)
  where active;

-- 3. The variant that carries an item's price.
create or replace function app.item_default_variant(p_item_id uuid)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$
  select variant.id
  from public.menu_item_variants as variant
  where variant.item_id = p_item_id
    and variant.active
  order by variant.sort_order, variant.created_at, variant.id
  limit 1;
$$;

revoke all on function app.item_default_variant(uuid) from public;
grant execute on function app.item_default_variant(uuid)
  to authenticated, service_role;

-- 4. Saving a price without a variant id updates the item's single active
--    variant instead of adding a second one. A new item gets "Regular".
create or replace function app.save_variant(
  p_id uuid,
  p_item_id uuid,
  p_name text,
  p_price_paise bigint,
  p_sku text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  target uuid := p_id;
  saved uuid;
begin
  if p_item_id is null then
    raise exception 'Variant needs an item' using errcode = '23502';
  end if;
  if p_price_paise is null or p_price_paise < 0 then
    raise exception 'Variant price must be zero or more' using errcode = '23514';
  end if;

  if target is null then
    select variant.id
    into target
    from public.menu_item_variants as variant
    where variant.item_id = p_item_id
      and variant.restaurant_id = restaurant
      and variant.active
    for update;
  end if;

  if target is null then
    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise, sku
    )
    values (
      restaurant,
      p_item_id,
      'Regular',
      p_price_paise,
      nullif(btrim(p_sku), '')
    )
    returning id into saved;
  else
    update public.menu_item_variants
    set
      price_paise = p_price_paise,
      sku = nullif(btrim(p_sku), '')
    where id = target
      and item_id = p_item_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;

  if saved is null then
    raise exception 'Variant was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

notify pgrst, 'reload schema';

-- >>> 20261202110000_floor_service_mode.sql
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

-- >>> 20261202120000_room_prices.sql
-- Room prices: the AC hall can charge its own item prices.
--
-- A price list may belong to a room (floor). A line is priced from the
-- room's list first, then the order type's list, then the item's base price.
-- All of it happens here in Postgres; the POS only shows the server quote.

alter table public.price_lists
  add column floor_id uuid references public.floors (id);

create index price_lists_floor_id_idx on public.price_lists (floor_id);

-- One base list per order type, and one list per order type and room.
alter table public.price_lists
  drop constraint price_lists_order_type_unique;

create unique index price_lists_base_unique
  on public.price_lists (restaurant_id, order_type)
  where floor_id is null;

create unique index price_lists_room_unique
  on public.price_lists (restaurant_id, order_type, floor_id)
  where floor_id is not null;

create or replace function app.ensure_price_lists()
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  kind public.order_type;
begin
  foreach kind in array array[
    'dine_in'::public.order_type,
    'takeaway'::public.order_type,
    'delivery'::public.order_type,
    'aggregator'::public.order_type
  ]
  loop
    insert into public.price_lists (restaurant_id, order_type, name)
    values (restaurant, kind, kind::text)
    on conflict (restaurant_id, order_type) where floor_id is null
    do nothing;
  end loop;
end;
$$;