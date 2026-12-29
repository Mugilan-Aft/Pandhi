-- Register support: line notes, held orders, manager discount approval,
-- and cash change. Totals stay in the existing billing functions.

alter table public.bills
add column note text;

alter table public.bill_lines
add column note text;

create table app.discount_approvals (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  rule_id uuid not null references public.discount_rules (id),
  caller_user_id uuid not null references auth.users (id),
  approver_user_id uuid not null references auth.users (id),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now()
);

create index discount_approvals_caller_idx
  on app.discount_approvals (caller_user_id, rule_id)
  where used_at is null;

alter table app.discount_approvals enable row level security;
alter table app.discount_approvals force row level security;
revoke all on table app.discount_approvals from anon, authenticated, public, service_role;

create table app.held_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  terminal_id uuid,
  order_type public.order_type not null,
  table_id uuid,
  customer_id uuid,
  lines jsonb not null,
  discount_ids uuid[] not null default '{}',
  note text,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now()
);

create index held_orders_restaurant_id_idx on app.held_orders (restaurant_id);

alter table app.held_orders enable row level security;
alter table app.held_orders force row level security;
revoke all on table app.held_orders from anon, authenticated, public, service_role;

create unique index customers_restaurant_phone_unique
  on public.customers (restaurant_id, phone)
  where phone is not null;

create or replace function app.discount_paise(
  p_rule_id uuid,
  p_subtotal_paise bigint,
  p_role public.staff_role
)
returns bigint
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  rule public.discount_rules%rowtype;
  raw_paise bigint;
  cap_paise bigint;
  minute_now integer;
  zone text;
begin
  if p_subtotal_paise is null or p_subtotal_paise < 0 then
    raise exception 'Subtotal must be zero or more' using errcode = '23514';
  end if;
  select * into rule
  from public.discount_rules
  where id = p_rule_id
    and active;
  if rule.id is null then
    return 0;
  end if;
  if rule.valid_from is not null and pg_catalog.now() < rule.valid_from then
    return 0;
  end if;
  if rule.valid_until is not null and pg_catalog.now() > rule.valid_until then
    return 0;
  end if;
  if rule.start_minute is not null and rule.end_minute is not null then
    select timezone into zone
    from public.restaurants
    where id = rule.restaurant_id;
    minute_now := (
      extract(hour from pg_catalog.now() at time zone zone)::integer * 60
      + extract(minute from pg_catalog.now() at time zone zone)::integer
    );
    if rule.start_minute <= rule.end_minute then
      if minute_now < rule.start_minute or minute_now > rule.end_minute then
        return 0;
      end if;
    elsif minute_now < rule.start_minute and minute_now > rule.end_minute then
      return 0;
    end if;
  end if;
  if rule.requires_manager_approval
    and p_role not in ('owner'::public.staff_role, 'manager'::public.staff_role)
    and not exists (
      select 1
      from app.discount_approvals as approval
      where approval.restaurant_id = rule.restaurant_id
        and approval.rule_id = rule.id
        and approval.caller_user_id = (select auth.uid())
        and approval.used_at is null
        and approval.expires_at > pg_catalog.now()
    )
  then
    raise exception 'Manager approval is required' using errcode = '42501';
  end if;
  if rule.kind = 'percent' then
    raw_paise := (p_subtotal_paise * rule.percent_bp) / 10000;
  else
    raw_paise := least(rule.flat_paise, p_subtotal_paise);
  end if;
  select max_paise into cap_paise
  from public.discount_role_caps
  where rule_id = rule.id
    and role = p_role;
  if cap_paise is not null then
    raw_paise := least(raw_paise, cap_paise);
  end if;
  return raw_paise;
end;
$$;

create or replace function app.approve_discount(p_rule_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid;
  restaurant uuid;
  failures integer;
  approver uuid;
  approval_id uuid;
begin
  caller := (select auth.uid());
  restaurant := (select app.current_restaurant_id());
  if caller is null or restaurant is null then
    return jsonb_build_object('status', 'denied');
  end if;
  if not exists (
    select 1
    from public.discount_rules
    where id = p_rule_id
      and restaurant_id = restaurant
      and active
      and requires_manager_approval
  ) then
    return jsonb_build_object('status', 'denied');
  end if;

  select count(*) into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = restaurant
    and attempt.caller_user_id = caller
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';
  if failures >= 5 then
    return jsonb_build_object('status', 'limited');
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, caller, false);
    return jsonb_build_object('status', 'denied');
  end if;

  select s.user_id into approver
  from public.staff as s
  where s.restaurant_id = restaurant
    and s.role in ('owner'::public.staff_role, 'manager'::public.staff_role)
    and s.active
    and s.pin_hash is not null
    and s.pin_hash = extensions.crypt(p_pin, s.pin_hash)
  limit 1;

  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (restaurant, caller, approver is not null);
  if approver is null then
    return jsonb_build_object('status', 'denied');
  end if;

  insert into app.discount_approvals (
    restaurant_id, rule_id, caller_user_id, approver_user_id, expires_at
  )
  values (
    restaurant, p_rule_id, caller, approver, pg_catalog.now() + interval '10 minutes'
  )
  returning id into approval_id;
  return jsonb_build_object('status', 'ok', 'approval_id', approval_id);
end;
$$;

create or replace function app.set_line_notes(
  p_bill_id uuid,
  p_notes text[],
  p_order_note text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  previous text;
  index integer;
  line_id uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if not exists (
    select 1 from public.bills
    where id = p_bill_id
      and restaurant_id = actor.restaurant_id
      and status = 'open'
  ) then
    raise exception 'Only an open bill can take a note' using errcode = '42501';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set note = nullif(left(btrim(coalesce(p_order_note, '')), 200), '')
  where id = p_bill_id;
  if p_notes is not null then
    for index in 1 .. cardinality(p_notes)
    loop
      select id into line_id
      from public.bill_lines
      where bill_id = p_bill_id
        and kind = 'item'
      order by sort_order
      offset index - 1
      limit 1;
      if line_id is not null then
        update public.bill_lines
        set note = nullif(left(btrim(coalesce(p_notes[index], '')), 120), '')
        where id = line_id;
      end if;
    end loop;
  end if;
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.place_register(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[],
  p_notes text[],
  p_order_note text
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
    p_discount_ids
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

create or replace function app.tender_result(
  p_due_paise bigint,
  p_tendered_paise bigint
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when p_due_paise is null or p_due_paise < 0
      or p_tendered_paise is null or p_tendered_paise < 0
      then null::jsonb
    when p_tendered_paise >= p_due_paise then
      jsonb_build_object(
        'applied_paise', p_due_paise,
        'change_paise', p_tendered_paise - p_due_paise,
        'short_paise', 0
      )
    else
      jsonb_build_object(
        'applied_paise', p_tendered_paise,
        'change_paise', 0,
        'short_paise', p_due_paise - p_tendered_paise
      )
  end;
$$;

create or replace function app.payment_remainder(
  p_due_paise bigint,
  p_amounts bigint[]
)
returns bigint
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when p_due_paise is null or p_due_paise < 0 then null
    else p_due_paise - coalesce((
      select sum(amount)
      from unnest(coalesce(p_amounts, '{}'::bigint[])) as amount
      where amount is not null and amount > 0
    ), 0)
  end;
$$;

create or replace function app.find_or_create_customer(p_phone text, p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  digits text;
  existing public.customers%rowtype;
  created uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  digits := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if digits !~ '^[0-9]{8,15}$' then
    raise exception 'Enter a phone number' using errcode = '22023';
  end if;
  select * into existing
  from public.customers
  where restaurant_id = actor.restaurant_id
    and phone = digits;
  if existing.id is not null then
    return jsonb_build_object(
      'id', existing.id,
      'name', existing.name,
      'phone', existing.phone,
      'created', false
    );
  end if;
  insert into public.customers (restaurant_id, name, phone)
  values (
    actor.restaurant_id,
    coalesce(nullif(left(btrim(coalesce(p_name, '')), 80), ''), 'Customer'),
    digits
  )
  returning id into created;
  return jsonb_build_object(
    'id', created,
    'name', coalesce(nullif(left(btrim(coalesce(p_name, '')), 80), ''), 'Customer'),
    'phone', digits,
    'created', true
  );
end;
$$;

create or replace function app.hold_order(
  p_order_type public.order_type,
  p_table_id uuid,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_lines jsonb,
  p_discount_ids uuid[],
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  held uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;
  insert into app.held_orders (
    restaurant_id, terminal_id, order_type, table_id, customer_id,
    lines, discount_ids, note, created_by
  )
  values (
    actor.restaurant_id,
    p_terminal_id,
    p_order_type,
    p_table_id,
    p_customer_id,
    p_lines,
    coalesce(p_discount_ids, '{}'::uuid[]),
    nullif(left(btrim(coalesce(p_note, '')), 200), ''),
    actor.user_id
  )
  returning id into held;
  return jsonb_build_object('id', held);
end;
$$;

create or replace function app.list_held_orders()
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
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', held.id,
      'order_type', held.order_type,
      'table_id', held.table_id,
      'customer_id', held.customer_id,
      'lines', held.lines,
      'discount_ids', held.discount_ids,
      'note', held.note,
      'created_at', held.created_at
    ) order by held.created_at)
    from app.held_orders as held
    where held.restaurant_id = actor.restaurant_id
  ), '[]'::jsonb);
end;
$$;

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
