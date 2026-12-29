-- Captains send kitchen tickets and call a manager.
-- They cannot discount, void, or settle. Void and settle already reject
-- the captain role inside billing_actor. Discount is rejected here.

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

create or replace function app.preview_bill(
  p_lines jsonb,
  p_order_type public.order_type,
  p_discount_ids uuid[],
  p_customer_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  chosen uuid[];
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_customer_id is not null and not exists (
    select 1
    from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if actor.role = 'captain' and coalesce(cardinality(p_discount_ids), 0) > 0 then
    raise exception 'A captain cannot discount' using errcode = '42501';
  end if;
  if actor.role = 'captain' then
    chosen := '{}'::uuid[];
  else
    chosen := app.membership_discount_ids(
      actor.restaurant_id,
      p_customer_id,
      p_discount_ids
    );
  end if;
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
    chosen
  ) || jsonb_build_object('order_type', p_order_type);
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
  if exists (
    select 1
    from public.staff as member
    where member.user_id = caller
      and member.restaurant_id = restaurant
      and member.role = 'captain'::public.staff_role
  ) then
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
  if actor.role = 'captain' and coalesce(cardinality(p_discount_ids), 0) > 0 then
    raise exception 'A captain cannot discount' using errcode = '42501';
  end if;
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
    case
      when actor.role = 'captain' then '{}'::uuid[]
      else coalesce(p_discount_ids, '{}'::uuid[])
    end,
    nullif(left(btrim(coalesce(p_note, '')), 200), ''),
    actor.user_id
  )
  returning id into held;
  return jsonb_build_object('id', held);
end;
$$;

create or replace function app.captain_send(
  p_table_id uuid,
  p_lines jsonb,
  p_notes text[],
  p_order_note text,
  p_terminal_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  open_bill uuid;
  placed jsonb;
  previous text;
  note_index integer;
  line_id uuid;
  fresh_count integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_table_id is null then
    raise exception 'A table is required' using errcode = '23502';
  end if;
  if not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;

  select id into open_bill
  from public.bills
  where restaurant_id = actor.restaurant_id
    and table_id = p_table_id
    and status = 'open'
  order by created_at
  limit 1;

  if open_bill is null then
    placed := app.place_order(
      p_table_id,
      'dine_in'::public.order_type,
      p_lines,
      null,
      p_terminal_id,
      '{}'::uuid[]
    );
    perform app.set_line_notes((placed->>'id')::uuid, p_notes, p_order_note);
    return placed;
  end if;

  placed := app.add_items(open_bill, p_lines);
  fresh_count := coalesce(cardinality(p_notes), 0);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if nullif(btrim(coalesce(p_order_note, '')), '') is not null then
    update public.bills
    set note = left(btrim(p_order_note), 200)
    where id = open_bill;
  end if;
  if fresh_count > 0 then
    for note_index in 1 .. fresh_count
    loop
      select id into line_id
      from public.bill_lines
      where bill_id = open_bill
        and kind = 'item'
      order by sort_order desc
      offset fresh_count - note_index
      limit 1;
      if line_id is not null then
        update public.bill_lines
        set note = nullif(left(btrim(coalesce(p_notes[note_index], '')), 120), '')
        where id = line_id;
      end if;
    end loop;
  end if;
  perform app.restore_bill_write(previous);
  return placed;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.request_table_bill(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  bill public.bills%rowtype;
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
  select * into bill
  from public.bills
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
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
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'bill_requested',
    jsonb_build_object('status', seated.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'bill_requested', 'total_paise', bill.total_paise)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'name', seated.name,
    'status', 'bill_requested',
    'bill_no', bill.bill_no,
    'total_paise', bill.total_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.call_manager(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  table_label text;
  notices jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'captain'::public.staff_role
  );
  select dining.name into table_label
  from public.dining_tables as dining
  where dining.id = p_table_id
    and dining.restaurant_id = actor.restaurant_id;
  if table_label is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    null,
    'call_manager',
    'Manager called',
    table_label || ' needs a manager.',
    null
  );
  return jsonb_build_object('table', table_label, 'notifications', notices);
end;
$$;

revoke all on function app.captain_send(uuid, jsonb, text[], text, uuid) from public;
revoke all on function app.request_table_bill(uuid) from public;
revoke all on function app.call_manager(uuid) from public;

grant execute on function app.captain_send(uuid, jsonb, text[], text, uuid) to authenticated, service_role;
grant execute on function app.request_table_bill(uuid) to authenticated, service_role;
grant execute on function app.call_manager(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
