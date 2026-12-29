create or replace function app.bulk_settled_bills(
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'billNo')
      from (
        select jsonb_build_object(
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'name', line.item_name,
              'variant', line.variant_name,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        order by settled.business_date, settled.bill_no
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.send_daily_sales_summaries()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant public.restaurants%rowtype;
  owner_id uuid;
  summary_day date;
  sales bigint;
  bill_count integer;
  average bigint;
  summary_body text;
  summary_title text;
  notices jsonb := '[]'::jsonb;
begin
  for restaurant in select * from public.restaurants
  loop
    summary_day := app.business_day(restaurant.id, pg_catalog.now()) - 1;
    select coalesce(sum(bill.total_paise), 0), count(*)::integer
    into sales, bill_count
    from public.bills as bill
    where bill.restaurant_id = restaurant.id
      and bill.status = 'settled'
      and bill.business_date = summary_day;
    average := case when bill_count = 0 then 0 else sales / bill_count end;
    summary_title := 'Daily sales ' || summary_day::text;
    summary_body := restaurant.name || ' ' || summary_day::text
      || '. Sales ' || trim(to_char(sales / 100.0, 'FM999999990.00'))
      || '. Bills ' || bill_count::text
      || '. Average ' || trim(to_char(average / 100.0, 'FM999999990.00'))
      || '.';
    for owner_id in
      select member.user_id
      from public.staff as member
      where member.restaurant_id = restaurant.id
        and member.role = 'owner'
        and member.active
    loop
      if exists (
        select 1
        from public.notifications as notice
        where notice.user_id = owner_id
          and notice.action = 'daily_sales'
          and notice.title = summary_title
      ) then
        continue;
      end if;
      insert into public.notifications (
        restaurant_id, user_id, action, title, body, amount_paise
      )
      values (
        restaurant.id, owner_id, 'daily_sales', summary_title, summary_body, sales
      );
      notices := notices || jsonb_build_array(jsonb_build_object(
        'user_id', owner_id,
        'title', summary_title,
        'body', summary_body,
        'action', 'daily_sales'
      ));
    end loop;
  end loop;
  return jsonb_build_object('notifications', notices);
end;
$$;

revoke all on function app.business_day(uuid, timestamptz) from public;
revoke all on function app.report_settled(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.report_cogs_paise(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.report_expense_paise(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.dashboard_today() from public;
revoke all on function app.report_directory() from public;
revoke all on function app.run_report(text, date, date, uuid, uuid, integer, integer) from public;
revoke all on function app.bulk_settled_bills(date, date, uuid, uuid) from public;
revoke all on function app.send_daily_sales_summaries() from public, anon, authenticated;

grant execute on function app.business_day(uuid, timestamptz) to authenticated, service_role;
grant execute on function app.dashboard_today() to authenticated, service_role;
grant execute on function app.report_directory() to authenticated, service_role;
grant execute on function app.run_report(text, date, date, uuid, uuid, integer, integer) to authenticated, service_role;
grant execute on function app.bulk_settled_bills(date, date, uuid, uuid) to authenticated, service_role;
grant execute on function app.send_daily_sales_summaries() to service_role;

notify pgrst, 'reload schema';

-- >>> 20261125155714_captain_service.sql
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

-- >>> 20261125164038_integrations.sql
-- Messaging queue, public bill links, and aggregator sales channels.
-- Every flag starts off. PhonePe, Paytm, and aggregator partner APIs are not called.

create or replace function app.flag_enabled(p_restaurant_id uuid, p_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is not null
    and p_restaurant_id is distinct from app.current_restaurant_id()
  then
    return false;
  end if;
  return coalesce(
    (
      select enabled
      from public.feature_flags
      where restaurant_id = p_restaurant_id
        and key = p_key
    ),
    false
  );
end;
$$;

insert into public.feature_flags (restaurant_id, key, enabled)
select restaurant.id, flag.key, false
from public.restaurants as restaurant
cross join (
  values ('whatsapp'), ('phonepe'), ('paytm'), ('aggregators')
) as flag (key)
on conflict (restaurant_id, key) do nothing;

create table public.sales_channels (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  code text not null,
  name text not null,
  commission_bp integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sales_channels_code_chk check (code in ('swiggy', 'zomato', 'other')),
  constraint sales_channels_commission_chk check (commission_bp between 0 and 10000),
  constraint sales_channels_restaurant_code_unique unique (restaurant_id, code)
);

create index sales_channels_restaurant_id_idx on public.sales_channels (restaurant_id);

create trigger sales_channels_touch_updated_at
before update on public.sales_channels
for each row execute function app.touch_updated_at();

insert into public.sales_channels (id, restaurant_id, code, name, commission_bp)
select seed.id, seed.restaurant_id, seed.code, seed.label, 0
from (
  values
    (
      '11111111-1111-4111-8111-11111111c101'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'swiggy',
      'Swiggy'
    ),
    (
      '11111111-1111-4111-8111-11111111c102'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'zomato',
      'Zomato'
    ),
    (
      '11111111-1111-4111-8111-11111111c103'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'other',
      'Other'
    ),
    (
      '22222222-2222-4222-8222-22222222c101'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'swiggy',
      'Swiggy'
    ),
    (
      '22222222-2222-4222-8222-22222222c102'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'zomato',
      'Zomato'
    ),
    (
      '22222222-2222-4222-8222-22222222c103'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'other',
      'Other'
    )
) as seed (id, restaurant_id, code, label)
where exists (
  select 1 from public.restaurants as restaurant where restaurant.id = seed.restaurant_id
)
on conflict (restaurant_id, code) do nothing;

insert into public.sales_channels (restaurant_id, code, name, commission_bp)
select restaurant.id, channel.code, channel.label, 0
from public.restaurants as restaurant
cross join (
  values ('swiggy', 'Swiggy'), ('zomato', 'Zomato'), ('other', 'Other')
) as channel (code, label)
where not exists (
  select 1
  from public.sales_channels as existing
  where existing.restaurant_id = restaurant.id
    and existing.code = channel.code
);

create table public.channel_prices (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  channel_id uuid not null references public.sales_channels (id),
  variant_id uuid not null references public.menu_item_variants (id),
  price_paise bigint not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint channel_prices_nonnegative_chk check (price_paise >= 0),
  constraint channel_prices_channel_variant_unique unique (channel_id, variant_id)
);

create index channel_prices_restaurant_id_idx on public.channel_prices (restaurant_id);

create trigger channel_prices_touch_updated_at
before update on public.channel_prices
for each row execute function app.touch_updated_at();

alter table public.bills
  add column sales_channel_id uuid references public.sales_channels (id),
  add column channel_commission_bp integer;

alter table public.bills
  add constraint bills_channel_commission_chk
  check (channel_commission_bp is null or channel_commission_bp between 0 and 10000);

create index bills_channel_day_idx
  on public.bills (restaurant_id, sales_channel_id, business_date);

create table public.message_log (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  kind text not null,
  template_id text not null,
  to_phone text not null,
  params jsonb not null default '{}'::jsonb,
  status text not null default 'queued',
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  provider_id text,
  cost_paise bigint,
  last_error text,
  bill_id uuid references public.bills (id),
  customer_id uuid references public.customers (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint message_log_kind_chk check (kind in ('otp', 'ebill', 'marketing')),
  constraint message_log_status_chk check (
    status in ('queued', 'sending', 'sent', 'failed', 'skipped')
  ),
  constraint message_log_attempts_chk check (attempts >= 0),
  constraint message_log_cost_chk check (cost_paise is null or cost_paise >= 0)
);

create index message_log_restaurant_id_idx on public.message_log (restaurant_id);
create index message_log_due_idx on public.message_log (status, next_attempt_at);

create trigger message_log_touch_updated_at
before update on public.message_log
for each row execute function app.touch_updated_at();

create table public.bill_links (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  token text not null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_links_token_unique unique (token),
  constraint bill_links_token_chk check (char_length(token) >= 32)
);

create index bill_links_restaurant_id_idx on public.bill_links (restaurant_id);
create index bill_links_bill_id_idx on public.bill_links (bill_id);

create trigger bill_links_touch_updated_at
before update on public.bill_links
for each row execute function app.touch_updated_at();

create table public.aggregator_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  payload jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index aggregator_events_restaurant_id_idx
  on public.aggregator_events (restaurant_id);

create trigger aggregator_events_touch_updated_at
before update on public.aggregator_events
for each row execute function app.touch_updated_at();

insert into public.message_log (
  restaurant_id, kind, template_id, to_phone, status, last_error
)
select restaurant.id, 'otp', 'none', '0000000000', 'skipped', 'Integration is off'
from public.restaurants as restaurant
where not exists (
  select 1 from public.message_log as existing
  where existing.restaurant_id = restaurant.id
);

insert into public.bill_links (restaurant_id, bill_id, token, expires_at)
select distinct on (bill.restaurant_id)
  bill.restaurant_id,
  bill.id,
  'seed' || replace(bill.restaurant_id::text, '-', ''),
  timestamptz '2000-01-01 00:00:00+00'
from public.bills as bill
where not exists (
  select 1 from public.bill_links as existing
  where existing.restaurant_id = bill.restaurant_id
)
order by bill.restaurant_id, bill.created_at;

insert into public.channel_prices (restaurant_id, channel_id, variant_id, price_paise)
select distinct on (channel.restaurant_id)
  channel.restaurant_id,
  channel.id,
  variant.id,
  variant.price_paise
from public.sales_channels as channel
join public.menu_item_variants as variant
  on variant.restaurant_id = channel.restaurant_id
where channel.code = 'swiggy'
  and not exists (
    select 1 from public.channel_prices as existing
    where existing.restaurant_id = channel.restaurant_id
  )
order by channel.restaurant_id, variant.created_at;

insert into public.aggregator_events (restaurant_id, payload)
select restaurant.id, '{"source":"unused"}'::jsonb
from public.restaurants as restaurant
where not exists (
  select 1 from public.aggregator_events as existing
  where existing.restaurant_id = restaurant.id
);