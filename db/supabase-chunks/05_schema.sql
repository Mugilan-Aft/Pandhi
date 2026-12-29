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

-- >>> 20261124133039_pos_register.sql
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