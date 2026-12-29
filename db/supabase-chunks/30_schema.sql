create or replace function app.merge_customers(p_source_id uuid, p_target_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  source_row public.customers%rowtype;
  target_row public.customers%rowtype;
  first_id uuid;
  second_id uuid;
  total_visits integer;
  total_spend bigint;
  latest_visit date;
  preserved_phone text;
  preserved_notes text;
  today date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_source_id is null or p_target_id is null or p_source_id = p_target_id then
    raise exception 'Choose two different customers to merge' using errcode = '22023';
  end if;

  -- Lock in deterministic order so concurrent merges cannot deadlock.
  first_id := least(p_source_id, p_target_id);
  second_id := greatest(p_source_id, p_target_id);
  perform 1 from public.customers where id = first_id and restaurant_id = actor.restaurant_id for update;
  perform 1 from public.customers where id = second_id and restaurant_id = actor.restaurant_id for update;

  select * into source_row
  from public.customers
  where id = p_source_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  select * into target_row
  from public.customers
  where id = p_target_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;

  if source_row.id is null or target_row.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;

  perform pg_catalog.set_config('app.bill_write', 'on', true);
  update public.bills
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;
  perform pg_catalog.set_config('app.bill_write', '', true);

  update public.loyalty_ledger
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.customer_visits
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.customer_memberships
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.message_log
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update app.held_orders
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  delete from app.phone_challenges
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  preserved_phone := coalesce(target_row.phone, source_row.phone);
  preserved_notes := case
    when target_row.notes is not null and source_row.notes is not null
      then target_row.notes || E'\n' || source_row.notes
    else coalesce(target_row.notes, source_row.notes)
  end;

  -- Release source phone before updating target so unique(restaurant_id, phone) holds.
  update public.customers
  set
    name = 'Merged customer',
    phone = null,
    birthday = null,
    anniversary = null,
    service_messages = false,
    service_consent_at = null,
    service_consent_method = null,
    marketing = false,
    marketing_consent_at = null,
    marketing_consent_method = null,
    notes = null,
    visit_count = 0,
    lifetime_spend_paise = 0,
    last_visit_on = null,
    phone_verified_until = null,
    deleted_at = pg_catalog.now()
  where id = source_row.id;

  select
    count(*)::integer,
    coalesce(sum(spend_paise), 0),
    max(business_date)
  into total_visits, total_spend, latest_visit
  from public.customer_visits
  where restaurant_id = actor.restaurant_id
    and customer_id = target_row.id
    and reversed_at is null;

  update public.customers
  set
    phone = preserved_phone,
    birthday = coalesce(target_row.birthday, source_row.birthday),
    anniversary = coalesce(target_row.anniversary, source_row.anniversary),
    notes = preserved_notes,
    visit_count = coalesce(total_visits, 0),
    lifetime_spend_paise = coalesce(total_spend, 0),
    last_visit_on = latest_visit
  where id = target_row.id;

  today := app.restaurant_today(actor.restaurant_id);
  perform app.enrol_by_spend(target_row.id);
  perform app.expire_loyalty(target_row.id, today);
  return app.customer_card(target_row.id);
end;
$$;

create or replace function app.delete_customer(p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  select * into saved
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null
  for update;
  if saved.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1 from public.bills
    where restaurant_id = actor.restaurant_id and customer_id = saved.id
  )
    or exists (
      select 1 from public.loyalty_ledger
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
    or exists (
      select 1 from public.customer_visits
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
    or exists (
      select 1 from public.message_log
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
  then
    raise exception 'This customer has bills or loyalty history. Merge them into another customer instead.'
      using errcode = '42501';
  end if;

  delete from app.phone_challenges
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  delete from public.customer_memberships
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  update app.held_orders
  set customer_id = null
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  delete from public.customers
  where id = saved.id
    and restaurant_id = actor.restaurant_id;

  return jsonb_build_object('id', saved.id, 'deleted', true);
end;
$$;

revoke all on function app.search_customers(text) from public, anon;
revoke all on function app.merge_customers(uuid, uuid) from public, anon;
revoke all on function app.delete_customer(uuid) from public, anon;

grant execute on function app.search_customers(text) to authenticated, service_role;
grant execute on function app.merge_customers(uuid, uuid) to authenticated, service_role;
grant execute on function app.delete_customer(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';

-- >>> 20261129232500_delete_unused_table.sql
-- Delete an unused dining table (only when the table has never had a bill).

create or replace function app.delete_table(p_table_id uuid)
returns void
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
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.bills
    where restaurant_id = actor.restaurant_id
      and table_id = saved.id
  ) then
    raise exception 'This table has bills and must be deactivated instead of deleted'
      using errcode = '23514';
  end if;

  if saved.status <> 'free' or exists (
    select 1
    from public.reservations
    where restaurant_id = actor.restaurant_id
      and table_id = saved.id
      and status = 'active'
  ) then
    raise exception 'Clear the table status or active reservation before deleting'
      using errcode = '23514';
  end if;

  update public.bill_events
  set table_id = null
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from app.table_reservations
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.reservations
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.service_requests
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.dining_tables
  where id = saved.id
    and restaurant_id = actor.restaurant_id;
end;
$$;

create or replace function app.tables_with_bills()
returns uuid[]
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
    'manager'::public.staff_role
  );
  return coalesce((
    select array_agg(t.id)
    from public.dining_tables as t
    where t.restaurant_id = actor.restaurant_id
      and exists (
        select 1
        from public.bills as b
        where b.restaurant_id = actor.restaurant_id
          and b.table_id = t.id
      )
  ), '{}'::uuid[]);
end;
$$;

revoke all on function app.delete_table(uuid) from public, anon;
revoke all on function app.tables_with_bills() from public, anon;
grant execute on function app.delete_table(uuid) to authenticated, service_role;
grant execute on function app.tables_with_bills() to authenticated, service_role;

notify pgrst, 'reload schema';

-- >>> 20261130152000_customer_abuse_protection.sql
create table app.customer_table_action_throttle (
  table_id uuid not null references public.dining_tables (id) on delete cascade,
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  action text not null,
  window_start timestamptz not null,
  count integer not null check (count > 0),
  primary key (table_id, action),
  constraint customer_table_action_throttle_action_chk
    check (action in ('request_bill', 'call_staff', 'customer_order'))
);

revoke all on table app.customer_table_action_throttle
from public, anon, authenticated, service_role;

alter table app.customer_table_action_throttle enable row level security;
alter table app.customer_table_action_throttle force row level security;

create table app.customer_action_ip_throttle (
  action text not null,
  ip_hash text not null check (ip_hash ~ '^[0-9a-f]{64}$'),
  window_start timestamptz not null,
  count integer not null check (count > 0),
  primary key (action, ip_hash, window_start),
  constraint customer_action_ip_throttle_action_chk
    check (action in ('place_customer_order', 'call_staff', 'request_bill', 'customer_feedback'))
);

revoke all on table app.customer_action_ip_throttle
from public, anon, authenticated, service_role;

alter table app.customer_action_ip_throttle enable row level security;
alter table app.customer_action_ip_throttle force row level security;

create index customer_action_ip_throttle_window_start_idx
  on app.customer_action_ip_throttle (window_start);

create or replace function app.consume_customer_table_action(
  p_table_id uuid,
  p_restaurant_id uuid,
  p_action text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  action_limit integer;
  action_window interval;
  action_count integer;
  now_at timestamptz := pg_catalog.clock_timestamp();
begin
  case p_action
    when 'request_bill' then
      action_limit := 1;
      action_window := interval '5 minutes';
    when 'call_staff' then
      action_limit := 3;
      action_window := interval '10 minutes';
    when 'customer_order' then
      action_limit := 5;
      action_window := interval '10 minutes';
    else
      return false;
  end case;

  insert into app.customer_table_action_throttle as throttle (
    table_id, restaurant_id, action, window_start, count
  )
  values (p_table_id, p_restaurant_id, p_action, now_at, 1)
  on conflict (table_id, action) do update
  set restaurant_id = excluded.restaurant_id,
      count = case
        when throttle.window_start <= now_at - action_window then 1
        else throttle.count + 1
      end,
      window_start = case
        when throttle.window_start <= now_at - action_window then now_at
        else throttle.window_start
      end
  returning count into action_count;

  return action_count <= action_limit;
end;
$$;

create or replace function app.consume_customer_action_ip_rate(
  p_action text,
  p_ip_hash text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  action_limit integer;
  hour_start timestamptz :=
    pg_catalog.date_trunc(
      'hour',
      pg_catalog.clock_timestamp() at time zone 'UTC'
    ) at time zone 'UTC';
  action_count integer;
begin
  case p_action
    when 'place_customer_order' then action_limit := 20;
    when 'call_staff' then action_limit := 30;
    when 'request_bill' then action_limit := 30;
    when 'customer_feedback' then action_limit := 10;
    else
      return false;
  end case;

  if p_ip_hash is null or p_ip_hash !~ '^[0-9a-f]{64}$' then
    return false;
  end if;

  delete from app.customer_action_ip_throttle
  where window_start < hour_start - interval '24 hours';

  insert into app.customer_action_ip_throttle as throttle (
    action, ip_hash, window_start, count
  )
  values (p_action, p_ip_hash, hour_start, 1)
  on conflict (action, ip_hash, window_start) do update
  set count = throttle.count + 1
  returning count into action_count;

  return action_count <= action_limit;
end;
$$;

revoke all on function app.consume_customer_table_action(uuid, uuid, text)
from public, anon, authenticated, service_role;
revoke all on function app.consume_customer_action_ip_rate(text, text)
from public, anon, authenticated;
grant execute on function app.consume_customer_action_ip_rate(text, text)
to service_role;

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
    and active
  for update;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;

  select * into bill
  from public.bills
  where table_id = seated.id
    and restaurant_id = seated.restaurant_id
    and status = 'open'
  order by created_at
  limit 1;
  if bill.id is null then
    raise exception 'This table has no open bill' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.bill_events as event
    where event.table_id = seated.id
      and event.action = 'bill_requested'
      and event.handled_at is null
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;

  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'request_bill'
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after
  )
  values (
    seated.restaurant_id,
    bill.id,
    seated.id,
    auth.uid(),
    'bill_requested',
    jsonb_build_object('status', seated.status, 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'bill_requested', 'total_paise', bill.total_paise)
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'ok', true,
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
  select * into seated
  from public.dining_tables
  where public.dining_tables.id = seated.id
    and qr_token = p_qr_token
    and active
  for update;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;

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
  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'customer_order'
  ) then
    return jsonb_build_object('error', 'Too many requests. Wait a moment and try again.');
  end if;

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
  bill_request jsonb;
begin
  if p_kind is null or p_kind not in ('call_staff', 'request_bill') then
    raise exception 'That request is not recognised' using errcode = '22023';
  end if;
  seated := app.customer_table(p_qr_token);

  if p_kind = 'request_bill' then
    bill_request := app.request_bill(p_qr_token);
    if bill_request ? 'error' then
      return bill_request;
    end if;
    insert into public.service_requests (restaurant_id, table_id, kind)
    values (seated.restaurant_id, seated.id, p_kind);
    return jsonb_build_object('ok', true, 'kind', p_kind);
  end if;

  select * into seated
  from public.dining_tables
  where public.dining_tables.id = seated.id
    and qr_token = p_qr_token
    and active
  for update;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;

  if exists (
    select 1
    from public.service_requests as request
    where request.table_id = seated.id
      and request.restaurant_id = seated.restaurant_id
      and request.kind = 'call_staff'
      and request.status = 'open'
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;
  if not app.consume_customer_table_action(
    seated.id,
    seated.restaurant_id,
    'call_staff'
  ) then
    return jsonb_build_object('error', 'Staff have already been notified.');
  end if;

  insert into public.service_requests (restaurant_id, table_id, kind)
  values (seated.restaurant_id, seated.id, p_kind);
  return jsonb_build_object('ok', true, 'kind', p_kind);
end;
$$;

alter table public.aggregator_events
  add column event_id text,
  add constraint aggregator_events_event_id_length_chk
    check (event_id is null or char_length(event_id) between 1 and 160);

create unique index aggregator_events_restaurant_event_id_uidx
  on public.aggregator_events (restaurant_id, event_id)
  where event_id is not null;

create or replace function app.record_aggregator_event(
  p_restaurant_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored_id uuid;
  event_id text;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Event payload must be an object' using errcode = '22023';
  end if;
  event_id := nullif(btrim(coalesce(p_payload->>'event_id', p_payload->>'id')), '');
  if event_id is null or char_length(event_id) > 160 then
    raise exception 'Event payload requires an event id' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.restaurants where id = p_restaurant_id
  ) then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;
  if not app.flag_enabled(p_restaurant_id, 'aggregators') then
    return jsonb_build_object('stored', false);
  end if;

  insert into public.aggregator_events (restaurant_id, event_id, payload)
  values (p_restaurant_id, event_id, p_payload)
  on conflict (restaurant_id, event_id) where event_id is not null
  do nothing
  returning id into stored_id;

  if stored_id is null then
    return jsonb_build_object('stored', false, 'duplicate', true);
  end if;
  return jsonb_build_object('stored', true, 'id', stored_id);
end;
$$;

revoke all on function app.record_aggregator_event(uuid, jsonb) from public;
grant execute on function app.record_aggregator_event(uuid, jsonb) to service_role;

notify pgrst, 'reload schema';

-- >>> 20261130162000_fix_record_aggregator_event_var.sql
-- Fix ambiguous local variable vs table column `event_id` in app.record_aggregator_event.
create or replace function app.record_aggregator_event(
  p_restaurant_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored_id uuid;
  v_event_id text;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Event payload must be an object' using errcode = '22023';
  end if;
  v_event_id := nullif(btrim(coalesce(p_payload->>'event_id', p_payload->>'id')), '');
  if v_event_id is null or char_length(v_event_id) > 160 then
    raise exception 'Event payload requires an event id' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.restaurants where id = p_restaurant_id
  ) then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;
  if not app.flag_enabled(p_restaurant_id, 'aggregators') then
    return jsonb_build_object('stored', false);
  end if;

  insert into public.aggregator_events (restaurant_id, event_id, payload)
  values (p_restaurant_id, v_event_id, p_payload)
  on conflict (restaurant_id, event_id) where event_id is not null
  do nothing
  returning id into stored_id;

  if stored_id is null then
    return jsonb_build_object('stored', false, 'duplicate', true);
  end if;
  return jsonb_build_object('stored', true, 'id', stored_id);
end;
$$;

revoke all on function app.record_aggregator_event(uuid, jsonb) from public;
grant execute on function app.record_aggregator_event(uuid, jsonb) to service_role;

notify pgrst, 'reload schema';

-- >>> 20261130170000_pos_payment_experience.sql
alter table public.restaurants
  add column require_upi_confirmation boolean not null default true;

alter table public.payments
  add column confirmed_without_utr boolean not null default false,
  add constraint payments_confirmed_without_utr_chk check (
    not confirmed_without_utr
    or (
      method = 'upi'
      and status = 'captured'
      and utr_last4 is null
      and confirmed_by is not null
    )
  );

create or replace function app.guard_upi_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  require_confirmation boolean;
begin
  if new.method <> 'upi' then
    return new;
  end if;

  if new.channel_id is null
    and new.provider_order_id is null
    and new.provider_payment_id is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Choose a UPI channel' using errcode = '23514';
  end if;
  if new.provider_payment_id is not null then
    new.source := 'webhook';
  end if;

  select restaurant.require_upi_confirmation into require_confirmation
  from public.restaurants as restaurant
  where restaurant.id = new.restaurant_id;
  require_confirmation := coalesce(require_confirmation, true);

  if new.status = 'pending'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
    and not require_confirmation
    and auth.uid() is not null
  then
    new.status := 'captured';
    new.confirmed_by := auth.uid();
    new.confirmed_at := pg_catalog.now();
    new.confirmed_without_utr := true;
  end if;

  if new.status = 'captured'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Enter the last 4 digits of the UTR, or a manager PIN'
      using errcode = '23514';
  end if;

  if new.confirmed_without_utr then
    if require_confirmation
      or new.status <> 'captured'
      or new.utr_last4 is not null
      or new.confirmed_by is null
    then
      raise exception 'UPI confirmation without a UTR is not allowed'
        using errcode = '42501';
    end if;
    if tg_op = 'INSERT' then
      insert into public.bill_events (
        restaurant_id, bill_id, actor_id, action, after
      )
      values (
        new.restaurant_id,
        new.bill_id,
        new.confirmed_by,
        'upi_confirmed_without_utr',
        jsonb_build_object(
          'payment_id', new.id,
          'confirmed_without_utr', true,
          'confirmed_by', new.confirmed_by
        )
      );
    end if;
  end if;

  return new;
end;
$$;

create or replace function app.get_upi_confirmation_setting()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  required boolean;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select restaurant.require_upi_confirmation into required
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  return coalesce(required, true);
end;
$$;

create or replace function app.save_upi_confirmation_setting(p_required boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved boolean;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_required is null then
    raise exception 'Choose whether UPI confirmation is required'
      using errcode = '23514';
  end if;
  update public.restaurants
  set require_upi_confirmation = p_required
  where id = actor.restaurant_id
  returning require_upi_confirmation into saved;
  return saved;
end;
$$;